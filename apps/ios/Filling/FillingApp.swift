import FillingCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct FillingApp: App {
    @StateObject private var game = GameModel(leaderboards: GameCenter())
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            GameScreen(game: game)
                .onAppear { game.start() }
                .task(id: phase) {
                    if phase == .active { _ = try? await game.leaderboards.signIn() }
                }
                .onChange(of: phase) { next in
                    if next == .background { saveInBackground() }
                }
        }
    }

    private func saveInBackground() {
        let app = UIApplication.shared
        let token = app.beginBackgroundTask(withName: "Save Filling")
        game.save()
        Task { [pending = game.pendingSave] in
            await pending?.value
            if token != .invalid { app.endBackgroundTask(token) }
        }
    }
}

struct GameScreen: View {
    @ObservedObject var game: GameModel
    @State private var metrics = WindowMetrics()
    @State private var sheet: GameSheet?
    @State private var afterSheet: (() -> Void)?
    @State private var confirmSolve = false
    @State private var importing = false
    @State private var exporting = false
    @State private var document: SaveDocument?

    var body: some View {
        GeometryReader { proxy in
            let layout = PlayLayout(size: proxy.size, metrics: metrics)
            ZStack {
                if let snapshot = game.snapshot {
                    controls(layout, snapshot: snapshot)
                        .disabled(game.busy)
                } else if !game.busy {
                    Button("Try again") { game.start() }
                }
                if game.showSpinner {
                    ProgressView("Making a board")
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .sheet(item: $sheet, onDismiss: {
                afterSheet?()
                afterSheet = nil
            }) { item in
                GameSheetView(item: item, size: layout.boardSize, params: game.snapshot?.params) { action in
                    afterSheet = { action(game) }
                    sheet = nil
                }
            }
        }
        .background(WindowReader(metrics: $metrics))
        .background(Color("Page"))
        .ignoresSafeArea()
        .foregroundStyle(Color(red: 28/255, green: 28/255, blue: 30/255))
        .alert("Solve this game?", isPresented: $confirmSolve) {
            Button("Cancel", role: .cancel) {}
            Button("Solve") { game.solve() }
        } message: {
            if game.dailyStatus()?.ranked == true { Text("This gives up your ranked run for today.") }
        }
        .alert(item: $game.notice) { notice in
            let title = Text(notice.title), message = Text(notice.message)
            guard let action = notice.action else {
                return Alert(title: title, message: message, dismissButton: .default(Text("OK")))
            }
            return Alert(title: title, message: message, primaryButton: .cancel(),
                         secondaryButton: .default(Text(action.label)) { action.run() })
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [SaveDocument.type, .data]) { result in
            do { game.importGame(try result.get()) }
            catch { game.report(error, title: "Could not import the save") }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: SaveDocument.type,
                      defaultFilename: "filling.sav") { result in
            document = nil
            if case .failure(let error) = result { game.report(error, title: "Could not export the save") }
        }
    }

    private func controls(_ layout: PlayLayout, snapshot: Snapshot) -> some View {
        let side = layout.side
        let stack = side == .upright ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        return stack {
            if side == .left { keypad(side) } else { bar(side, snapshot) }
            PuzzleBoard(game: game, snapshot: snapshot, side: side,
                        acceptsInput: sheet == nil && !importing && !exporting && !confirmSolve && game.notice == nil)
                .frame(width: layout.boardSize.width, height: layout.boardSize.height)
                .id(metrics.orientation.rawValue)
            if side == .left { bar(side, snapshot) } else { keypad(side) }
        }
        .padding(layout.insets)
        .environment(\.layoutDirection, .leftToRight)
    }

    private func bar(_ side: Side, _ snapshot: Snapshot) -> some View {
        let upright = side == .upright
        let stack = upright ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        let line = Color.black.opacity(0.18)
        return stack {
            if side == .right { history(side, snapshot) } else { menu(snapshot) }
            Spacer(minLength: 0)
            if let status = snapshot.daily { DailyLabel(game: game, initial: status, upright: upright) }
            Spacer(minLength: 0)
            if side == .right { menu(snapshot) } else { history(side, snapshot) }
        }
        .font(.system(size: 21, weight: .medium))
        .buttonStyle(.plain)
        .padding(upright ? .horizontal : .vertical, PlayLayout.edge)
        .frame(width: upright ? nil : PlayLayout.bar, height: upright ? PlayLayout.bar : nil)
        .overlay(alignment: upright ? .bottom : side == .right ? .trailing : .leading) {
            line.frame(width: upright ? nil : 1, height: upright ? 1 : nil)
        }
    }

    @ViewBuilder
    private func history(_ side: Side, _ snapshot: Snapshot) -> some View {
        let undo = Button(action: game.undo) { icon("arrow.uturn.backward", "Undo") }.disabled(!snapshot.canUndo)
        let redo = Button(action: game.redo) { icon("arrow.uturn.forward", "Redo") }.disabled(!snapshot.canRedo)
        if side == .right { redo; undo } else { undo; redo }
    }

    private func icon(_ name: String, _ label: String) -> some View {
        Image(systemName: name).frame(width: 44, height: 44).contentShape(Rectangle()).accessibilityLabel(label)
    }

    private func menu(_ snapshot: Snapshot) -> some View {
        Menu {
            Button("New game") { game.newGame() }
            Button("Daily challenge", action: game.offerDaily)
            Button("Daily leaderboard") {
                Task {
                    do { try await game.leaderboards.show() }
                    catch { game.report(error, title: "Daily leaderboard") }
                }
            }
            Divider()
            Button("Hint", action: game.hint)
            Button("Restart", action: game.restart)
            Button("Solve") { confirmSolve = true }
            Divider()
            Menu("Board size") {
                ForEach(GameStore.presets, id: \.self) { preset in
                    Button { game.newGame(preset) } label: {
                        sizeLabel("\(preset.width)×\(preset.height)", current: snapshot.params == preset)
                    }
                }
                Button { sheet = .custom } label: {
                    sizeLabel("Custom…", current: !GameStore.presets.contains(snapshot.params))
                }
            }
            Divider()
            Button("How to play") { sheet = .help }
            Link("Support and privacy", destination: URL(string: "https://reliqlabs.github.io/filling/")!)
            Button("Open game ID…") { sheet = .open }
            ShareLink("Share game ID", item: snapshot.gameId)
            Button("Import save…") { importing = true }
            Button("Export save…") {
                if let data = game.exportGame() {
                    document = SaveDocument(data: data)
                    exporting = true
                }
            }
            Button("Licences") { sheet = .licences }
        } label: {
            icon("line.3.horizontal", "Menu")
        }
        .menuOrder(.fixed)
        .tint(.primary)
    }

    @ViewBuilder
    private func sizeLabel(_ title: String, current: Bool) -> some View {
        if current { Label(title, systemImage: "checkmark") } else { Text(title) }
    }

    private func keypad(_ side: Side) -> some View {
        let upright = side == .upright
        return VStack(spacing: 8) {
            ForEach(0..<(upright ? 2 : 5), id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(0..<(upright ? 5 : 2), id: \.self) { column in
                        let value = keyValue(side, row, column)
                        Button { game.press(value) } label: {
                            Text(value == 0 ? "Clear" : String(value))
                                .font(.system(size: value == 0 ? 17 : 23, weight: .medium))
                                .lineLimit(1).minimumScaleFactor(0.75)
                                .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44, maxHeight: .infinity)
                                .background(.white, in: RoundedRectangle(cornerRadius: 11))
                                .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(upright ? .vertical : .horizontal, 8)
        .padding(upright ? .horizontal : .vertical, PlayLayout.edge)
        .frame(width: upright ? nil : PlayLayout.pad, height: upright ? PlayLayout.pad : nil)
        .frame(maxWidth: upright ? 416 : nil, maxHeight: upright ? nil : 416)
    }

    private func keyValue(_ side: Side, _ row: Int, _ column: Int) -> UInt8 {
        switch side {
        case .upright: UInt8((5 * row + column + 1) % 10)
        case .right: UInt8((5 * column + 5 - row) % 10)
        case .left: UInt8((5 * (1 - column) + row + 1) % 10)
        }
    }
}

extension GameModel {
    func press(_ value: UInt8) {
        if let message = enter(value), UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement, argument: message)
        }
    }
}

private struct DailyLabel: View {
    let game: GameModel
    let initial: DailyStatus
    let upright: Bool
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if phase == .active && !initial.completed {
                TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                    label(game.dailyStatus() ?? initial)
                }
            } else {
                label(initial)
            }
        }
        .font(.system(size: upright ? 14 : 12).monospacedDigit())
        .multilineTextAlignment(.center)
        .lineLimit(upright ? 1 : 3)
        .minimumScaleFactor(0.6)
    }

    private func label(_ daily: DailyStatus) -> Text {
        let suffix = daily.assisted ? "Assisted" : daily.completed ? "Complete" : ""
        let prefix = (daily.practice ? "Practice" : "Daily") + (upright ? " " : "\n")
        let separator = upright ? " · " : "\n"
        return Text(prefix + dailyTime(daily.elapsedMs) + (suffix.isEmpty ? "" : separator + suffix))
    }
}
