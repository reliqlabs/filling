import Combine
import FillingCore
import Foundation

@MainActor
final class GameModel: ObservableObject {
    struct Notice: Identifiable {
        struct Action {
            let label: String
            let run: @MainActor () -> Void
        }

        let id = UUID()
        let title: String
        let message: String
        /// Offered next to Cancel. Without one, the notice only has OK.
        var action: Action?
    }

    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var busy = false
    @Published private(set) var showSpinner = false
    @Published private(set) var selected: Set<Int> = []
    @Published private(set) var cursor: Int?
    /// The square the last hint filled, until the next move.
    @Published private(set) var hinted: Int?
    @Published private(set) var boardNumber = 0
    @Published private(set) var successes = 0
    @Published var notice: Notice?

    private var order: [UInt32] = []
    private var session: (any SessionProtocol)?
    private let load: @Sendable () throws -> any SessionProtocol
    private let write: @Sendable (String) throws -> Void
    private(set) var pendingSave: Task<Void, Never>?
    private(set) var submission: Task<Void, Never>?
    let leaderboards: any Leaderboards

    init(leaderboards: any Leaderboards,
         load: @escaping @Sendable () throws -> any SessionProtocol = GameStore.load,
         write: @escaping @Sendable (String) throws -> Void = GameStore.write) {
        self.leaderboards = leaderboards
        self.load = load
        self.write = write
    }

    @discardableResult
    func start() -> Task<Void, Never>? {
        guard session == nil else { return nil }
        return generate { [load] in
            let session = try load()
            return (session, Outcome(snapshot: session.snapshot(now: .now), solvedNow: false, dailyResult: nil))
        }
    }

    @discardableResult
    func newGame(_ params: Params? = nil) -> Task<Void, Never>? {
        guard let session, let params = params ?? snapshot?.params else { return nil }
        return keepingRank("Leave") {
            self.generate {
                (session, try session.newGame(params: params, seed: GameStore.seed, now: .now))
            }
        }
    }

    func open(_ id: String) {
        guard let session else { return }
        keepingRank("Leave") {
            self.generate { (session, try session.openId(id: id, now: .now)) }
        }
    }

    func offerDaily() {
        guard !busy, dailyStatus()?.ranked != true else { return }
        notice = Notice(title: "Daily challenge",
                        message: "The clock starts when the board appears. Only your first try each day is ranked.",
                        action: .init(label: "Start") { self.startDaily() })
    }

    func startDaily() {
        guard let session else { return }
        generate { (session, try session.startDaily(now: .now)) }
    }

    func importGame(_ url: URL) {
        guard let session else { return }
        keepingRank("Leave") {
            self.generate {
                let bytes = try GameStore.readFile(url)
                let imported = try session.importSave(bytes: bytes, now: .now)
                return (session, Outcome(snapshot: imported, solvedNow: false, dailyResult: nil))
            }
        }
    }

    /// Asks before `go` gives up the day's only ranked run.
    @discardableResult
    private func keepingRank<T>(_ label: String, _ go: @escaping @MainActor () -> T?) -> T? {
        guard !busy, dailyStatus()?.ranked == true else { return go() }
        notice = Notice(title: "Give up your ranked run?",
                        message: "You get one ranked run a day. Later tries today are practice.",
                        action: .init(label: label) { _ = go() })
        return nil
    }

    func exportGame() -> Data? { busy ? nil : session?.exportSave() }

    @discardableResult
    private func generate(_ make: @escaping @Sendable () throws -> (any SessionProtocol, Outcome)) -> Task<Void, Never>? {
        guard !busy else { return nil }
        busy = true
        return Task {
            let spinner = Task {
                try await Task.sleep(for: .milliseconds(300))
                showSpinner = true
            }
            defer {
                spinner.cancel()
                showSpinner = false
                busy = false
            }
            do {
                let (session, outcome) = try await Task.detached(priority: .userInitiated, operation: make).value
                self.session = session
                apply(outcome, replacing: true)
            } catch {
                report(error)
            }
        }
    }

    func save() {
        guard let session else { return }
        let value = session.autosave(now: .now)
        pendingSave = Task.detached(priority: .utility) { [weak self, pendingSave, write] in
            await pendingSave?.value
            do {
                try write(value)
            } catch {
                await self?.report(error, title: "Could not save the game")
            }
        }
    }

    func select(_ index: Int) {
        guard !busy, let snapshot, snapshot.cells.indices.contains(index),
              !snapshot.cells[index].isClue, !selected.contains(index) else { return }
        selected.insert(index)
        order.append(UInt32(index))
    }

    func clearSelection() {
        selected.removeAll(keepingCapacity: true)
        order.removeAll(keepingCapacity: true)
    }

    func touchDown(_ index: Int?) {
        guard !busy else { return }
        cursor = nil
        clearSelection()
        if let index { select(index) }
    }

    func moveCursor(_ arrow: BoardGeometry.Arrow, in board: BoardGeometry) {
        guard !busy else { return }
        cursor = board.moving(cursor, arrow)
    }

    func toggleCursor() {
        guard !busy, let cursor else { return }
        if selected.remove(cursor) == nil {
            select(cursor)
        } else {
            order.removeAll { $0 == UInt32(cursor) }
        }
    }

    func enter(_ value: UInt8) -> String? {
        guard !busy, let session, let snapshot else { return nil }
        let cells: [UInt32]
        if !order.isEmpty {
            cells = order
        } else if let cursor, !snapshot.cells[cursor].isClue {
            cells = [UInt32(cursor)]
        } else { return nil }
        do {
            let outcome = try session.setCells(cells: cells, value: value, now: .now)
            apply(outcome)
            if !snapshot.completed && outcome.snapshot.completed { return "Board complete" }
            if zip(snapshot.cells, outcome.snapshot.cells).contains(where: {
                $1.state == .error && ($0.state != .error || $0.value != $1.value)
            }) {
                return "Entry made an error"
            }
        } catch {
            report(error)
        }
        return nil
    }

    func hint() {
        keepingRank("Use a hint") { self.fillHint() }
    }

    private func fillHint() {
        guard !busy, let session, let before = snapshot?.cells else { return }
        do {
            let outcome = try session.hint(selection: order, cursor: cursor.map(UInt32.init), now: .now)
            apply(outcome)
            hinted = before.indices.first { before[$0].value != outcome.snapshot.cells[$0].value }
        } catch { report(error) }
    }

    func solve() {
        guard !busy, let session else { return }
        do { apply(try session.solve(now: .now)) }
        catch { report(error) }
    }

    func undo() {
        guard !busy, let session, snapshot?.canUndo == true else { return }
        apply(session.undo(now: .now))
    }

    func redo() {
        guard !busy, let session, snapshot?.canRedo == true else { return }
        apply(session.redo(now: .now))
    }

    func restart() {
        guard !busy, let session else { return }
        // A ranked run only clears the board. Its clock keeps going.
        if let daily = dailyStatus(), !daily.ranked { startDaily() }
        else { apply(session.restart(now: .now)) }
    }

    private func apply(_ outcome: Outcome, replacing: Bool = false) {
        if replacing || outcome.snapshot.gameId != snapshot?.gameId || outcome.snapshot.params != snapshot?.params
            || outcome.snapshot.daily?.date != snapshot?.daily?.date {
            cursor = nil
            boardNumber += 1
        }
        clearSelection()
        hinted = nil
        snapshot = outcome.snapshot
        save()
        if outcome.solvedNow { successes += 1 }
        if let result = outcome.dailyResult { finishDaily(result) }
    }

    func dailyStatus() -> DailyStatus? {
        busy ? snapshot?.daily : session?.dailyStatus(now: .now)
    }

    private func finishDaily(_ result: DailyResult) {
        submission = Task { [boardNumber] in
            let status: String
            var retry: Notice.Action?
            if result.practice {
                status = "Practice run. Not ranked."
            } else if result.assisted {
                status = "Assisted. Not ranked."
            } else if !result.rankable {
                status = "Finished after the daily reset. Not ranked."
            } else {
                do {
                    try await leaderboards.submitDaily(elapsedMs: result.elapsedMs, date: result.date)
                    status = "Score submitted"
                } catch {
                    status = "Not submitted: \(error.localizedDescription)"
                    retry = .init(label: "Try again") { self.finishDaily(result) }
                }
            }
            guard self.boardNumber == boardNumber, !busy else { return }
            notice = Notice(title: "Daily challenge complete",
                            message: "\(dailyTime(result.elapsedMs)) · \(status)", action: retry)
        }
    }

    func report(_ error: Error, title: String = "Filling") {
        let message: String
        switch error as? FillingError {
        case .InvalidParams(let reason), .InvalidId(let reason), .InvalidSave(let reason),
             .InvalidMove(let reason), .NoHint(let reason), .NoSolution(let reason), .DailyExpired(let reason):
            message = reason
        default: message = error.localizedDescription
        }
        notice = Notice(title: title, message: message)
    }
}
