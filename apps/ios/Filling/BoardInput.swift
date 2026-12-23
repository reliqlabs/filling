import GameController
import SwiftUI

struct BoardInput: UIViewRepresentable {
    let game: GameModel
    let board: BoardGeometry
    @Binding var zoom: BoardGeometry.Zoom
    let enabled: Bool

    func makeUIView(context: Context) -> Surface { Surface(self) }

    func updateUIView(_ view: Surface, context: Context) {
        view.input = self
        view.isUserInteractionEnabled = enabled
        if enabled { view.focus() } else { view.reset() }
    }

    final class Surface: UIView {
        var input: BoardInput
        private var finger: UITouch?
        private var last = CGPoint.zero
        private var pinch: Pinch?

        private struct Pinch {
            let a: UITouch
            let b: UITouch
            let start: CGPoint
            let distance: CGFloat
            let board: BoardGeometry
        }

        init(_ input: BoardInput) {
            self.input = input
            super.init(frame: .zero)
            isMultipleTouchEnabled = true
            backgroundColor = .clear
            for name in [UIWindow.didBecomeKeyNotification, .GCKeyboardDidConnect] {
                NotificationCenter.default.addObserver(self, selector: #selector(focus), name: name, object: nil)
            }
            NotificationCenter.default.addObserver(self, selector: #selector(resignFirstResponder),
                name: .GCKeyboardDidDisconnect, object: nil)
        }

        required init?(coder: NSCoder) { nil }

        override var canBecomeFirstResponder: Bool { input.enabled && GCKeyboard.coalesced != nil }

        // Without this, a menu opened while the board has focus shows the software keyboard.
        private let noKeyboard = UIView()
        override var inputView: UIView? { noKeyboard }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            focus()
        }

        @objc func focus() {
            guard !isFirstResponder, window?.isKeyWindow == true, input.enabled else { return }
            if let presented = window?.rootViewController?.presentedViewController {
                if presented.isBeingDismissed {
                    presented.transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] _ in self?.focus() }
                }
                return
            }
            becomeFirstResponder()
        }

        func reset() {
            finger = nil
            pinch = nil
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard input.enabled, let active = event?.touches(for: self) else { return }
            focus()
            if active.count == 1, let touch = touches.first {
                finger = touch
                last = touch.location(in: self)
                input.game.touchDown(input.board.index(at: last))
            } else if active.count >= 2, pinch == nil {
                finger = nil
                var touches = active.makeIterator()
                let a = touches.next()!, b = touches.next()!
                let (center, distance) = measure(a, b)
                pinch = Pinch(a: a, b: b, start: center, distance: distance, board: input.board)
            }
        }

        private func measure(_ a: UITouch, _ b: UITouch) -> (CGPoint, CGFloat) {
            let p = a.location(in: self), q = b.location(in: self)
            let center = CGPoint(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2)
            return (center, max(1, hypot(q.x - p.x, q.y - p.y)))
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard input.enabled else { return }
            if let pinch {
                let (center, distance) = measure(pinch.a, pinch.b)
                input.zoom = pinch.board.zoomed(from: pinch.start, to: center, factor: distance / pinch.distance)
            } else if let finger, touches.contains(finger) {
                for touch in event?.coalescedTouches(for: finger) ?? [finger] {
                    drag(to: touch.location(in: self))
                }
            }
        }

        private func drag(to point: CGPoint) {
            input.board.traverse(from: last, to: point, visit: input.game.select)
            last = point
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            if let finger, touches.contains(finger) {
                drag(to: finger.location(in: self))
                self.finger = nil
            }
            if let pinch, touches.contains(pinch.a) || touches.contains(pinch.b) { self.pinch = nil }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { reset() }

        override var keyCommands: [UIKeyCommand]? {
            guard input.enabled else { return nil }
            return [UIKeyModifierFlags.command, .control].flatMap { modifier in
                [("z", modifier), ("z", modifier.union(.shift)), ("n", modifier)].map { key, flags in
                    let command = UIKeyCommand(input: key, modifierFlags: flags, action: #selector(shortcut(_:)))
                    command.wantsPriorityOverSystemBehavior = true
                    return command
                }
            }
        }

        @objc private func shortcut(_ command: UIKeyCommand) {
            guard input.enabled else { return }
            if command.input == "n" { input.game.newGame() }
            else if command.modifierFlags.contains(.shift) { input.game.redo() }
            else { input.game.undo() }
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let unhandled = presses.filter { press in
                guard input.enabled, let key = press.key,
                      key.modifierFlags.intersection([.command, .control, .alternate]).isEmpty else { return true }
                let game = input.game
                switch key.keyCode {
                case .keyboardLeftArrow: game.moveCursor(.left, in: input.board)
                case .keyboardRightArrow: game.moveCursor(.right, in: input.board)
                case .keyboardUpArrow: game.moveCursor(.up, in: input.board)
                case .keyboardDownArrow: game.moveCursor(.down, in: input.board)
                case .keyboardSpacebar: game.toggleCursor()
                case .keyboardDeleteOrBackspace, .keyboardDeleteForward: game.press(0)
                case .keyboardEscape: game.clearSelection()
                case .keyboardH: game.hint()
                default:
                    guard let digit = UInt8(key.charactersIgnoringModifiers), digit <= 9 else { return true }
                    game.press(digit)
                }
                return false
            }
            if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
        }
    }
}
