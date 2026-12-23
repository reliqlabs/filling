package org.reliq.filling

import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.roundToInt

internal class Grid(
    private val width: Int,
    private val height: Int,
    private val viewWidth: Int,
    private val viewHeight: Int,
    private val inset: Int,
    private val rotation: Int,
    val zoom: Float = 1f,
    panX: Float = 0f,
    panY: Float = 0f,
) {
    private val portraitWidth = (if (rotation % 2 == 0) viewWidth else viewHeight) - 2 * inset
    private val portraitHeight = (if (rotation % 2 == 0) viewHeight else viewWidth) - 2 * inset
    private val straight = minOf(portraitWidth / width, portraitHeight / height)
    private val turned = minOf(portraitWidth / height, portraitHeight / width)
    val turn = ((if (turned > straight) 1 else 0) - rotation + 4) % 4
    val tile = (maxOf(1, straight, turned) * zoom).roundToInt()
    val columns = if (turn % 2 == 0) width else height
    val rows = if (turn % 2 == 0) height else width
    val pixelWidth = columns * tile
    val pixelHeight = rows * tile
    val left = origin(viewWidth, pixelWidth, panX)
    val top = origin(viewHeight, pixelHeight, panY)

    private fun origin(view: Int, grid: Int, pan: Float): Int {
        val center = (view - grid) / 2
        return if (center >= inset) center else (center + pan.roundToInt()).coerceIn(view - grid - inset, inset)
    }

    fun transform(focusX: Float, focusY: Float, dx: Float, dy: Float, factor: Float): Grid {
        val scale = (zoom * factor).coerceIn(1f, 4f)
        fun offset(focus: Float, delta: Float, origin: Int, size: Int, view: Int): Float {
            if (scale == 1f) return 0f
            return focus + delta - view / 2f + (origin + size / 2f - focus) * scale / zoom
        }
        return Grid(width, height, viewWidth, viewHeight, inset, rotation, scale,
            offset(focusX, dx, left, pixelWidth, viewWidth),
            offset(focusY, dy, top, pixelHeight, viewHeight))
    }

    /** This grid, or the whole board if the square is out of view. */
    fun showing(index: Int): Grid {
        val square = rect(index)
        val visible = square.x >= 0 && square.y >= 0 && square.x + tile <= viewWidth && square.y + tile <= viewHeight
        return if (visible) this else transform(0f, 0f, 0f, 0f, 0f)
    }

    fun index(column: Int, row: Int): Int = when (turn) {
        0 -> row * width + column
        1 -> (height - 1 - column) * width + row
        2 -> (height - 1 - row) * width + width - 1 - column
        else -> column * width + width - 1 - row
    }

    fun column(index: Int) = when (turn) {
        0 -> index % width
        1 -> height - 1 - index / width
        2 -> width - 1 - index % width
        else -> index / width
    }

    fun row(index: Int) = when (turn) {
        0 -> index / width
        1 -> index % width
        2 -> height - 1 - index / width
        else -> width - 1 - index % width
    }

    data class Rect(val x: Int, val y: Int, val size: Int)
    fun rect(index: Int) = Rect(left + column(index) * tile, top + row(index) * tile, tile)

    fun move(cursor: Int?, dx: Int, dy: Int): Int = if (cursor == null) index(0, 0) else index(
        (column(cursor) + dx).coerceIn(0, columns - 1),
        (row(cursor) + dy).coerceIn(0, rows - 1),
    )

    fun hit(x: Float, y: Float): Int? {
        if (x < left || y < top || x >= left + pixelWidth || y >= top + pixelHeight) return null
        return index((x - left).toInt() / tile, (y - top).toInt() / tile)
    }

    // Visit grid crossings in travel order. A corner crossing enters only the diagonal square.
    fun trace(x: Float, y: Float, endX: Float, endY: Float, visit: (Int) -> Unit) {
        var col = floor((x - left) / tile).toInt()
        var row = floor((y - top) / tile).toInt()
        val lastCol = floor((endX - left) / tile).toInt()
        val lastRow = floor((endY - top) / tile).toInt()
        val stepX = lastCol.compareTo(col)
        val stepY = lastRow.compareTo(row)
        while (col != lastCol || row != lastRow) {
            val edgeX = left + (if (stepX > 0) col + 1 else col) * tile
            val edgeY = top + (if (stepY > 0) row + 1 else row) * tile
            val nextX = if (col == lastCol) Float.POSITIVE_INFINITY else abs((edgeX - x) * (endY - y))
            val nextY = if (row == lastRow) Float.POSITIVE_INFINITY else abs((edgeY - y) * (endX - x))
            if (nextX <= nextY) col += stepX
            if (nextY <= nextX) row += stepY
            if (col in 0 until columns && row in 0 until rows) visit(index(col, row))
        }
    }
}
