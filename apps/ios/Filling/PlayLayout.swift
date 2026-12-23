import SwiftUI

struct PlayLayout {
    static let bar: CGFloat = 60
    static let pad: CGFloat = 120
    static let edge: CGFloat = 22
    let side: Side
    let insets: EdgeInsets
    let boardSize: CGSize

    @MainActor
    init(size: CGSize, metrics: WindowMetrics) {
        let safe = metrics.safe
        if size.width > size.height, size.height < 600, UIDevice.current.userInterfaceIdiom == .phone {
            side = metrics.orientation == .landscapeLeft ? .left : .right
            // Landscape safe areas are symmetric. Preserve the portrait cutout and home-button margins instead.
            let top = metrics.portrait?.top ?? max(safe.left, safe.right, 20)
            let bottom = metrics.portrait?.bottom ?? (safe.bottom > 0 ? 34 : 0)
            insets = EdgeInsets(top: 0, leading: side == .left ? bottom : top,
                                bottom: 0, trailing: side == .left ? top : bottom)
            boardSize = CGSize(width: max(0, size.width - top - bottom - Self.bar - Self.pad), height: size.height)
        } else {
            side = .upright
            insets = EdgeInsets(top: safe.top, leading: safe.left, bottom: safe.bottom, trailing: safe.right)
            boardSize = CGSize(width: max(0, size.width - safe.left - safe.right),
                               height: max(0, size.height - safe.top - safe.bottom - Self.bar - Self.pad))
        }
    }
}

struct WindowMetrics: Equatable {
    var orientation: UIInterfaceOrientation = .unknown
    var safe: UIEdgeInsets = .zero
    var portrait: UIEdgeInsets?
}

struct WindowReader: UIViewControllerRepresentable {
    @Binding var metrics: WindowMetrics

    func makeUIViewController(context: Context) -> Reader {
        let reader = Reader()
        reader.changed = { orientation, safe in
            let next = WindowMetrics(orientation: orientation, safe: safe,
                                     portrait: orientation.isPortrait ? safe : metrics.portrait)
            if metrics != next { metrics = next }
        }
        return reader
    }

    func updateUIViewController(_ controller: Reader, context: Context) {}

    final class Reader: UIViewController {
        var changed: ((UIInterfaceOrientation, UIEdgeInsets) -> Void)?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
            NotificationCenter.default.addObserver(self, selector: #selector(update),
                name: UIDevice.orientationDidChangeNotification, object: nil)
        }

        override func viewSafeAreaInsetsDidChange() {
            super.viewSafeAreaInsetsDidChange()
            update()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            update()
        }

        override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
            super.viewWillTransition(to: size, with: coordinator)
            coordinator.animate(alongsideTransition: { _ in self.update() }, completion: { _ in self.update() })
        }

        @objc private func update() {
            DispatchQueue.main.async { [weak self] in
                guard let window = self?.view.window, let scene = window.windowScene else { return }
                self?.changed?(scene.effectiveGeometry.interfaceOrientation, window.safeAreaInsets)
            }
        }
    }
}
