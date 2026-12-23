import FillingCore
import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import Logic
#endif

@MainActor
struct GameModelTests {
    @Test func generatingRejectsOtherInputUntilReady() async {
        let game = GameModel(leaderboards: Scores(), load: { FakeSession() }, write: { _ in })
        await game.start()?.value
        let pending = game.newGame()
        #expect(game.busy)
        game.touchDown(0)
        _ = game.enter(4)
        game.undo()
        #expect(game.newGame() == nil)
        #expect(game.snapshot?.gameId == "first")
        await pending?.value
        #expect(!game.busy)
        #expect(game.snapshot?.gameId == "next")
        #expect(game.selected.isEmpty)
        await game.pendingSave?.value
    }

    @Test(arguments: [true, false])
    func scoreConfirmationOnlyReachesItsOwnBoard(replaced: Bool) async throws {
        let scores = Scores()
        let game = GameModel(leaderboards: scores, load: { FakeSession() }, write: { _ in })
        await game.start()?.value
        game.touchDown(0)
        _ = game.enter(1)
        let submission = try #require(game.submission)
        #expect(game.notice == nil)
        if replaced { await game.newGame()?.value }
        scores.response.continuation.yield(())
        await submission.value
        #expect(scores.submitted == [66_030])
        if replaced {
            #expect(game.notice == nil)
            #expect(game.snapshot?.gameId == "next")
        } else {
            #expect(game.notice?.message == "1:06.03 · Score submitted")
        }
        await game.pendingSave?.value
    }

    @Test func givingUpTheRankedRunNeedsConfirmation() async {
        let game = GameModel(leaderboards: Scores(), load: { FakeSession(ranked: true) }, write: { _ in })
        await game.start()?.value
        game.hint()
        #expect(game.hinted == nil)
        #expect(game.newGame() == nil)
        #expect(!game.busy)
        #expect(game.snapshot?.gameId == "first")
        game.hint()
        game.notice?.action?.run()
        #expect(game.hinted == 0)
        await game.pendingSave?.value
    }

    @Test func failedSubmissionCanBeTriedAgain() async {
        let scores = Scores()
        scores.failures = 1
        let game = GameModel(leaderboards: scores, load: { FakeSession() }, write: { _ in })
        await game.start()?.value
        game.touchDown(0)
        _ = game.enter(1)
        await game.submission?.value
        #expect(game.notice?.message.hasPrefix("1:06.03 · Not submitted: ") == true)
        game.notice?.action?.run()
        scores.response.continuation.yield(())
        await game.submission?.value
        #expect(scores.submitted == [66_030, 66_030])
        #expect(game.notice?.message == "1:06.03 · Score submitted")
        #expect(game.notice?.action == nil)
        await game.pendingSave?.value
    }

    @Test func hintedSquareStaysMarkedUntilTheNextMove() async {
        let game = GameModel(leaderboards: Scores(), load: { FakeSession() }, write: { _ in })
        await game.start()?.value
        game.hint()
        #expect(game.hinted == 0)
        game.touchDown(0)
        #expect(game.hinted == 0)
        _ = game.enter(2)
        #expect(game.hinted == nil)
        await game.pendingSave?.value
    }

    @Test func savesFinishInMoveOrderIncludingBackgroundSave() async {
        let history = History()
        let game = GameModel(leaderboards: Scores(), load: { FakeSession() }, write: history.append)
        await game.start()?.value
        for value: UInt8 in [4, 2, 0] {
            game.touchDown(0)
            _ = game.enter(value)
        }
        game.save()
        await game.pendingSave?.value
        #expect(history.values == ["first:0", "first:4", "first:2", "first:0", "first:0"])
    }
}

private final class History: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    var values: [String] { lock.withLock { entries } }
    func append(_ value: String) { lock.withLock { entries.append(value) } }
}

@MainActor
private final class Scores: Leaderboards {
    let response = AsyncStream<Void>.makeStream()
    var submitted: [UInt64] = []
    var failures = 0

    func submitDaily(elapsedMs: UInt64, date: String) async throws {
        submitted.append(elapsedMs)
        if failures > 0 {
            failures -= 1
            throw URLError(.notConnectedToInternet)
        }
        var events = response.stream.makeAsyncIterator()
        _ = await events.next()
    }
    func signIn() async throws -> Bool { true }
    func show() async throws { Issue.record("Unexpected leaderboard request") }
}

private final class FakeSession: SessionProtocol, @unchecked Sendable {
    private var board: Snapshot

    init(ranked: Bool = false) {
        board = Snapshot(
            params: Params(width: 1, height: 1, allowCluelessRegions: false),
            cells: [Cell(value: 0, isClue: false, state: .open, wallRight: true, wallBelow: true)],
            completed: false, canUndo: true, canRedo: false, gameId: "first", seedId: nil,
            daily: DailyStatus(date: "2026-12-22", elapsedMs: 0, assisted: false, completed: false,
                               practice: false, ranked: ranked)
        )
    }

    func snapshot(now: ClockSample) -> Snapshot { board }
    func autosave(now: ClockSample) -> String { "\(board.gameId):\(board.cells[0].value)" }
    func newGame(params: Params, seed: String, now: ClockSample) throws -> Outcome {
        board.gameId = "next"
        board.daily = nil
        return Outcome(snapshot: board, solvedNow: false, dailyResult: nil)
    }
    func setCells(cells: [UInt32], value: UInt8, now: ClockSample) throws -> Outcome {
        board.cells[0].value = value
        let result = DailyResult(date: "2026-12-22", elapsedMs: 66_030, assisted: false, rankable: true, practice: false)
        return Outcome(snapshot: board, solvedNow: value == 1, dailyResult: value == 1 ? result : nil)
    }
    func undo(now: ClockSample) -> Outcome { fatalError("Undo during generation") }
    func redo(now: ClockSample) -> Outcome { fatalError() }
    func restart(now: ClockSample) -> Outcome { fatalError() }
    func dailyStatus(now: ClockSample) -> DailyStatus? { board.daily }
    func exportSave() -> Data { fatalError() }
    func importSave(bytes: Data, now: ClockSample) throws -> Snapshot { fatalError() }
    func openId(id: String, now: ClockSample) throws -> Outcome { fatalError() }
    func startDaily(now: ClockSample) throws -> Outcome { fatalError() }
    func solve(now: ClockSample) throws -> Outcome { fatalError() }
    func hint(selection: [UInt32], cursor: UInt32?, now: ClockSample) throws -> Outcome {
        board.cells[0].value = 4
        return Outcome(snapshot: board, solvedNow: false, dailyResult: nil)
    }
}
