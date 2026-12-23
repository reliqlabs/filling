package org.reliq.filling

import androidx.compose.runtime.*
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.receiveAsFlow
import uniffi.filling_native.*
import java.io.IOException
import kotlin.random.Random

internal val presets = listOf(Params(9u, 7u, false), Params(13u, 9u, false), Params(17u, 13u, false))
internal fun seed() = Random.nextLong(100_000_000_000_000L, 1_000_000_000_000_000L).toString()

/** [action] is offered next to Cancel. Without one, the notice only has OK. */
internal data class Notice(val title: String, val message: String, val action: String? = null, val run: () -> Unit = {})

internal class GameModel(
    load: () -> SessionInterface,
    private val clock: () -> ClockSample,
    write: (String) -> Unit,
    private val leaderboards: Leaderboards,
    private val worker: CoroutineDispatcher = Dispatchers.IO,
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate),
) {
    private lateinit var session: SessionInterface
    private val saves = Channel<String>(Channel.UNLIMITED)
    private val successes = Channel<Unit>(Channel.CONFLATED)
    val solved = successes.receiveAsFlow()
    var board by mutableStateOf<Snapshot?>(null, referentialEqualityPolicy())
        private set
    var generation by mutableIntStateOf(0)
        private set
    var busy by mutableStateOf(true)
        private set
    var daily by mutableStateOf<DailyStatus?>(null)
        private set
    var cursor by mutableStateOf<Int?>(null)
        private set
    /** The square the last hint filled, until the next move. */
    var hinted by mutableStateOf<Int?>(null)
        private set
    val selection = mutableStateSetOf<Int>()
    var announcement by mutableStateOf("")
        private set
    var notice by mutableStateOf<Notice?>(null)

    init {
        scope.launch(worker) {
            for (text in saves) {
                try {
                    write(text)
                } catch (e: IOException) {
                    scope.launch { error("Could not save game", e) }
                }
            }
        }
        scope.launch {
            session = withContext(worker) { load() }
            replace(session.snapshot(clock()))
            busy = false
        }
    }

    fun save() {
        if (::session.isInitialized) saves.trySend(session.autosave(clock()))
    }

    fun tick() {
        if (!busy) daily = session.dailyStatus(clock())
    }

    fun clearSelection() {
        if (!busy) selection.clear()
    }

    fun select(index: Int) {
        if (!busy && !board!!.cells[index].isClue) selection.add(index)
    }

    fun touch(index: Int?) {
        if (busy) return
        cursor = null
        selection.clear()
        index?.let(::select)
    }

    fun arrow(grid: Grid, dx: Int, dy: Int) {
        if (!busy) cursor = grid.move(cursor, dx, dy)
    }

    fun toggleCursor() {
        if (busy) return
        cursor?.let { if (!selection.remove(it)) select(it) }
    }

    fun enter(value: Int) {
        if (busy) return
        val targets = if (selection.isNotEmpty()) selection.map(Int::toUInt)
            else listOf(cursor?.toUInt() ?: return)
        change { setCells(targets, value.toUByte(), clock()) }
    }

    fun hint() = keepingRank("Use a hint", ::fillHint)

    private fun fillHint() {
        val before = board?.cells ?: return
        change { hint(selection.map(Int::toUInt), cursor?.toUInt(), clock()) }
        val after = board!!.cells
        if (after !== before) hinted = after.indices.firstOrNull { after[it].value != before[it].value }
    }
    fun solve() = change { solve(clock()) }
    fun undo() { if (board?.canUndo == true) change { undo(clock()) } }
    fun redo() { if (board?.canRedo == true) change { redo(clock()) } }
    fun restart() {
        if (busy) return
        // A ranked run only clears the board. Its clock keeps going.
        if (session.dailyStatus(clock())?.ranked == false) startDaily() else change { restart(clock()) }
    }

    private inline fun change(action: SessionInterface.() -> Outcome) {
        if (busy) return
        val previous = board!!
        try {
            val result = session.action()
            val next = result.snapshot
            board = next
            daily = next.daily
            hinted = null
            selection.clear()
            save()
            announcement = when {
                next.completed && !previous.completed -> "Board complete"
                next.cells.indices.any { i ->
                    next.cells[i].state == CellState.ERROR && next.cells[i] != previous.cells[i]
                } -> "Entry in error"
                else -> ""
            }
            if (result.solvedNow) successes.trySend(Unit)
            result.dailyResult?.let(::finish)
        } catch (e: FillingException) {
            error("Filling", e)
        }
    }

    fun newGame(params: Params? = board?.params) {
        if (params != null) keepingRank("Leave") { generate { newGame(params, seed(), clock()).snapshot } }
    }

    fun openId(id: String) = keepingRank("Leave") { generate { openId(id.trim(), clock()).snapshot } }
    fun importSave(read: () -> ByteArray) = keepingRank("Leave") { generate { importSave(read(), clock()) } }

    fun offerDaily() {
        if (busy || session.dailyStatus(clock())?.ranked == true) return
        notice = Notice("Daily challenge",
            "The clock starts when the board appears. Only your first try each day is ranked.", "Start", ::startDaily)
    }

    private fun startDaily() = generate { startDaily(clock()).snapshot }

    /** Asks before [go] gives up the day's only ranked run. */
    private fun keepingRank(label: String, go: () -> Unit) {
        if (busy || session.dailyStatus(clock())?.ranked != true) return go()
        notice = Notice("Give up your ranked run?",
            "You get one ranked run a day. Later tries today are practice.", label, go)
    }

    private fun generate(action: SessionInterface.() -> Snapshot) {
        if (busy) return
        busy = true
        scope.launch {
            try {
                replace(withContext(worker) { session.action() })
            } catch (e: FillingException) {
                error("Could not open game", e)
            } catch (e: IOException) {
                error("Could not import save", e)
            } catch (e: SecurityException) {
                error("Could not import save", e)
            } finally {
                busy = false
            }
        }
    }

    private fun replace(snapshot: Snapshot) {
        generation++
        board = snapshot
        daily = snapshot.daily
        hinted = null
        selection.clear()
        cursor = null
        announcement = ""
        notice = null
        save()
    }

    fun exportSave(write: (ByteArray) -> Unit) {
        if (busy) return
        val bytes = session.exportSave()
        scope.launch {
            try {
                withContext(worker) { write(bytes) }
            } catch (e: IOException) {
                error("Could not export save", e)
            } catch (e: SecurityException) {
                error("Could not export save", e)
            }
        }
    }

    fun showLeaderboard() {
        if (busy) return
        val current = generation
        leaderboards.show { reason ->
            if (reason != null && current == generation) notice = Notice("Daily leaderboard", reason)
        }
    }

    private fun finish(result: DailyResult) = finish(result, retry = false)

    private fun finish(result: DailyResult, retry: Boolean) {
        val current = generation
        fun report(message: String, action: String? = null) {
            if (current == generation) {
                notice = Notice("Daily challenge complete", "${dailyTime(result.elapsedMs)} · $message", action) {
                    finish(result, retry = true)
                }
            }
        }
        when {
            result.practice -> report("Practice run. Not ranked.")
            result.assisted -> report("Assisted. Not ranked.")
            !result.rankable -> report("Finished after the daily reset. Not ranked.")
            else -> leaderboards.submitDaily(result.elapsedMs, result.date, signIn = retry) { reason ->
                if (reason == null) report("Score submitted") else report("Not submitted: $reason", "Try again")
            }
        }
    }

    private fun error(title: String, e: Exception) {
        notice = Notice(title, e.localizedMessage ?: "The operation failed.")
    }
}
