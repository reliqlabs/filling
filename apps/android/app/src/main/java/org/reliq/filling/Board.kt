package org.reliq.filling

import android.animation.ValueAnimator
import android.graphics.Paint
import android.os.Build
import android.view.accessibility.AccessibilityManager
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.*
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.flow.collectLatest
import uniffi.filling_native.Cell
import uniffi.filling_native.CellState
import uniffi.filling_native.Snapshot

private val digits = Array(10) { it.toString() }
private val Selected = Color(0xFFB3B3B3)
private val Hinted = Color(0xFFFFE680)
private val Error = Color(0xFFFFD9D9)
private val Complete = Color(0xFFE6E6E6)
private val Cursor = Color(0xFF808080)
private const val Player = 0xFF009900.toInt()

@Composable
internal fun Board(model: GameModel, board: Snapshot, grid: Grid, transform: (Grid) -> Unit) {
    val feedback = LocalHapticFeedback.current
    val flash = remember(model.generation) { Animatable(0f) }
    LaunchedEffect(flash) {
        model.solved.collectLatest {
            feedback.performHapticFeedback(if (Build.VERSION.SDK_INT >= 30) HapticFeedbackType.Confirm else HapticFeedbackType.LongPress)
            if (Build.VERSION.SDK_INT < 26 || ValueAnimator.areAnimatorsEnabled()) {
                flash.snapTo(0.55f)
                flash.animateTo(0f, tween(360))
            }
        }
    }
    LaunchedEffect(model.hinted) {
        model.hinted?.let { transform(grid.showing(it)) }
    }
    val paint = remember(grid.tile) {
        Paint(Paint.ANTI_ALIAS_FLAG).apply {
            textAlign = Paint.Align.CENTER
            textSize = grid.tile * 0.75f
        }
    }
    val baseline = remember(paint) { (grid.tile - paint.ascent() - paint.descent()) / 2f }
    Box(Modifier.fillMaxSize().clipToBounds().gestures(model, grid, transform)
        .semantics { isTraversalGroup = true }) {
        Canvas(Modifier.fillMaxSize()) {
            val origin = Offset(grid.left.toFloat(), grid.top.toFloat())
            val extent = Size(grid.pixelWidth.toFloat(), grid.pixelHeight.toFloat())
            val inset = 8.dp.toPx()
            drawRoundRect(Color.White, origin - Offset(inset, inset),
                Size(extent.width + 2 * inset, extent.height + 2 * inset), CornerRadius(12.dp.toPx()))
            val tile = grid.tile.toFloat()
            val square = Size(tile, tile)
            val wall = maxOf(2f, tile / 16f)
            for (row in 0 until grid.rows) for (col in 0 until grid.columns) {
                val index = grid.index(col, row)
                val cell = board.cells[index]
                val color = when {
                    index in model.selection -> Selected
                    index == model.hinted -> Hinted
                    cell.state == CellState.ERROR -> Error
                    cell.state == CellState.COMPLETE -> Complete
                    else -> Color.White
                }
                val at = origin + Offset(col * tile, row * tile)
                if (color != Color.White) drawRect(color, at, square)
                if (cell.value.toInt() != 0) {
                    paint.color = if (cell.isClue) android.graphics.Color.BLACK else Player
                    drawContext.canvas.nativeCanvas.drawText(digits[cell.value.toInt()], at.x + tile / 2, at.y + baseline, paint)
                }
                if (index == model.cursor) {
                    val pad = tile / 8f
                    drawRect(Cursor, at + Offset(pad, pad), Size(tile - 2 * pad, tile - 2 * pad), style = Stroke(wall))
                }
            }
            for (col in 1 until grid.columns) {
                val start = origin + Offset(col * tile + 0.5f, 0f)
                drawLine(Color.Black, start, start + Offset(0f, extent.height), 1f)
            }
            for (row in 1 until grid.rows) {
                val start = origin + Offset(0f, row * tile + 0.5f)
                drawLine(Color.Black, start, start + Offset(extent.width, 0f), 1f)
            }
            for (row in 0 until grid.rows) for (col in 0 until grid.columns) {
                val cell = board.cells[grid.index(col, row)]
                val at = origin + Offset(col * tile, row * tile)
                if (cell.wallRight) wall(at, tile, grid.turn, wall)
                if (cell.wallBelow) wall(at, tile, (grid.turn + 1) % 4, wall)
            }
            drawRect(Color.Black, origin, extent, style = Stroke(wall))
            if (flash.value > 0) drawRect(Color.White.copy(alpha = flash.value), origin, extent)
        }
        // A node per square makes zooming a big grid slow, so add them only for a screen reader.
        if (!accessibilityEnabled()) return@Box
        val tile = with(LocalDensity.current) { grid.tile.toDp() }
        for (row in 0 until grid.rows) for (col in 0 until grid.columns) {
            val index = grid.index(col, row)
            val cell = board.cells[index]
            val rect = grid.rect(index)
            val isSelected = index in model.selection
            Box(Modifier.offset { IntOffset(rect.x, rect.y) }.requiredSize(tile).semantics {
                traversalIndex = (row * grid.columns + col).toFloat()
                contentDescription = cell.description(row, col) + if (index == model.hinted) ", from a hint" else ""
                selected = isSelected
                if (!cell.isClue && !model.busy) onClick("Select") { model.select(index); true }
            })
        }
    }
}

@Composable
private fun accessibilityEnabled(): Boolean {
    val context = LocalContext.current
    val manager = remember(context) { context.getSystemService(AccessibilityManager::class.java) }
    var enabled by remember(manager) { mutableStateOf(manager.isEnabled) }
    DisposableEffect(manager) {
        val listener = AccessibilityManager.AccessibilityStateChangeListener { enabled = it }
        manager.addAccessibilityStateChangeListener(listener)
        enabled = manager.isEnabled
        onDispose { manager.removeAccessibilityStateChangeListener(listener) }
    }
    return enabled
}

internal fun Cell.description(row: Int, column: Int): String {
    val number = when {
        isClue -> "clue $value"
        value.toInt() == 0 -> "blank"
        else -> value.toString()
    }
    return "Row ${row + 1}, column ${column + 1}, $number" + if (state == CellState.ERROR) ", in an error" else ""
}

private fun DrawScope.wall(at: Offset, tile: Float, side: Int, width: Float) {
    val x = Offset(tile, 0f)
    val y = Offset(0f, tile)
    val start = when (side) { 0 -> at + x; 1 -> at + y; else -> at }
    drawLine(Color.Black, start, start + if (side % 2 == 0) y else x, width, StrokeCap.Square)
}

@OptIn(ExperimentalComposeUiApi::class)
@Composable
private fun Modifier.gestures(model: GameModel, grid: Grid, transform: (Grid) -> Unit): Modifier {
    val current by rememberUpdatedState(grid)
    val update by rememberUpdatedState(transform)
    return pointerInput(model.generation, model.busy) {
        if (model.busy) return@pointerInput
        awaitEachGesture {
            val first = awaitFirstDown()
            var previous = first.position
            var layout = current
            var selecting = true
            model.touch(layout.hit(previous.x, previous.y))
            first.consume()
            do {
                val event = awaitPointerEvent()
                if (event.changes.size > 1) selecting = false
                if (event.changes.count { it.pressed && it.previousPressed } >= 2) {
                    val focus = event.calculateCentroid(useCurrent = false)
                    val pan = event.calculatePan()
                    layout = layout.transform(focus.x, focus.y, pan.x, pan.y, event.calculateZoom())
                    update(layout)
                } else if (selecting) {
                    val pointer = event.changes.single()
                    fun drag(point: Offset) {
                        layout.trace(previous.x, previous.y, point.x, point.y, model::select)
                        previous = point
                    }
                    for (point in pointer.historical) drag(point.position)
                    drag(pointer.position)
                }
                event.changes.forEach { it.consume() }
            } while (event.changes.any { it.pressed })
        }
    }
}
