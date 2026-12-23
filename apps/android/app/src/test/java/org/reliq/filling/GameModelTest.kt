package org.reliq.filling

import kotlinx.coroutines.*
import org.junit.Assert.*
import org.junit.Test
import uniffi.filling_native.*
import kotlin.coroutines.CoroutineContext

class GameModelTest {
    // Running the newest job first exposes saves that accidentally race each other.
    private class Worker : CoroutineDispatcher() {
        val jobs = ArrayDeque<Runnable>()
        override fun dispatch(context: CoroutineContext, block: Runnable) { jobs.addLast(block) }
        fun drain() { while (jobs.isNotEmpty()) jobs.removeLast().run() }
    }

    private class Games : Leaderboards {
        var pending: ((String?) -> Unit)? = null
        var askedToSignIn = false
        override fun signIn() = Unit
        override fun show(done: (String?) -> Unit) = error("Unexpected leaderboard UI")
        override fun submitDaily(elapsedMs: ULong, date: String, signIn: Boolean, done: (String?) -> Unit) {
            check(pending == null)
            askedToSignIn = signIn
            pending = done
        }
    }

    private class Fake : SessionInterface {
        private val blank = Cell(0u, false, CellState.OPEN, true, true)
        var board = Snapshot(Params(1u, 1u, false), listOf(blank), false, false, false, "initial", null, null)
        var result: DailyResult? = null
        var starts = 0
        var moves = 0
        var hintTargets = emptyList<UInt>()
        override fun snapshot(now: ClockSample) = board
        override fun autosave(now: ClockSample) = "${board.gameId}:${board.cells.first().value}"
        override fun setCells(cells: List<UInt>, value: UByte, now: ClockSample): Outcome {
            moves++
            board = board.copy(cells = listOf(blank.copy(value = value)), completed = result != null)
            return Outcome(board, result != null, result)
        }
        override fun newGame(params: Params, seed: String, now: ClockSample): Outcome {
            starts++
            board = board.copy(gameId = "new", cells = listOf(blank), completed = false)
            return Outcome(board, false, null)
        }
        override fun openId(id: String, now: ClockSample): Outcome = throw FillingException.InvalidId("Bad ID")
        override fun dailyStatus(now: ClockSample) = board.daily
        override fun startDaily(now: ClockSample): Outcome = error("Unexpected daily")
        override fun hint(selection: List<UInt>, cursor: UInt?, now: ClockSample): Outcome {
            hintTargets = selection
            val last = board.cells.lastIndex
            board = board.copy(cells = board.cells.dropLast(1) + board.cells[last].copy(value = 4u))
            return Outcome(board, false, null)
        }
        override fun solve(now: ClockSample): Outcome = error("Unexpected solve")
        override fun restart(now: ClockSample): Outcome = error("Unexpected restart")
        override fun undo(now: ClockSample): Outcome = error("Unexpected undo")
        override fun redo(now: ClockSample): Outcome = error("Unexpected redo")
        override fun exportSave(): ByteArray = error("Unexpected export")
        override fun importSave(bytes: ByteArray, now: ClockSample): Snapshot = error("Unexpected import")
    }

    private val worker = Worker()
    private val session = Fake()
    private val games = Games()
    private val written = mutableListOf<String>()
    private val model = GameModel({ session }, { ClockSample(10, 10u) }, written::add, games,
        worker, CoroutineScope(SupervisorJob() + Dispatchers.Unconfined))

    private fun enter(value: Int) {
        model.touch(0)
        model.enter(value)
    }

    @Test fun loadingDisablesInputAndOnlyOneGenerationRuns() {
        enter(1)
        worker.drain()
        model.touch(0)
        model.newGame()
        assertTrue(model.busy)
        model.newGame()
        model.enter(4)
        worker.drain()
        assertEquals(0, session.moves)
        assertEquals(1, session.starts)
        assertTrue(model.selection.isEmpty())
        assertFalse(model.busy)
        assertEquals("new:0", written.last())
    }

    @Test fun hintsFollowTheDragOrderSkippingCluesAndRepeatedSquares() {
        val blank = session.board.cells.single()
        session.board = session.board.copy(params = Params(4u, 1u, false),
            cells = listOf(blank, blank.copy(value = 1u, isClue = true), blank, blank))
        worker.drain()
        model.touch(3)
        listOf(2, 1, 0, 2).forEach(model::select)
        model.hint()
        assertEquals(listOf(3u, 2u, 0u), session.hintTargets)
    }

    @Test fun hintedSquareStaysMarkedUntilTheNextMove() {
        val blank = session.board.cells.single()
        session.board = session.board.copy(params = Params(2u, 1u, false), cells = listOf(blank, blank))
        worker.drain()
        model.hint()
        assertEquals(1, model.hinted)
        model.touch(0)
        assertEquals(1, model.hinted)
        model.enter(2)
        assertNull(model.hinted)
    }

    @Test fun everySaveCapturesItsMoveAndTheLastOneWins() {
        worker.drain()
        enter(2)
        enter(3)
        model.save()
        model.newGame()
        worker.drain()
        assertEquals(listOf("initial:0", "initial:2", "initial:3", "initial:3", "new:0"), written)
    }

    @Test fun failedOpenLeavesTheBoardPlayable() {
        worker.drain()
        enter(2)
        model.openId("bad")
        worker.drain()
        assertEquals("Bad ID", model.notice?.message)
        assertEquals(2, model.board!!.cells.single().value.toInt())
        enter(3)
        worker.drain()
        assertEquals("initial:3", written.last())
    }

    @Test fun lateScoreCannotInterruptANewBoard() {
        worker.drain()
        session.result = DailyResult("2026-05-01", 98_430u, false, true, false)
        enter(1)
        assertNull(model.notice)
        model.newGame()
        worker.drain()
        games.pending!!(null)
        assertNull(model.notice)
    }

    @Test fun rejectedScoreShowsTheReasonAndCanBeTriedAgain() {
        worker.drain()
        session.result = DailyResult("2026-05-01", 98_430u, false, true, false)
        enter(1)
        assertNull(model.notice)
        games.pending!!("Offline")
        assertEquals("1:38.43 · Not submitted: Offline", model.notice?.message)
        assertFalse(games.askedToSignIn)
        games.pending = null
        model.notice!!.run()
        assertTrue(games.askedToSignIn)
        games.pending!!(null)
        assertEquals("1:38.43 · Score submitted", model.notice?.message)
        assertNull(model.notice?.action)
    }

    @Test fun givingUpTheRankedRunNeedsConfirmation() {
        session.board = session.board.copy(daily = DailyStatus("2026-05-01", 0u, false, false, false, true))
        worker.drain()
        model.hint()
        assertNull(model.hinted)
        model.newGame()
        assertFalse(model.busy)
        assertEquals(0, session.starts)
        model.hint()
        model.notice!!.run()
        assertEquals(0, model.hinted)
    }

    @Test fun assistedRunNeverReachesTheProvider() {
        worker.drain()
        session.result = DailyResult("2026-05-01", 98_430u, true, false, false)
        enter(1)
        assertNull(games.pending)
        assertEquals("1:38.43 · Assisted. Not ranked.", model.notice?.message)
    }
}
