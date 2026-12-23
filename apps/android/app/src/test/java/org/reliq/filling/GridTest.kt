package org.reliq.filling

import org.junit.Assert.*
import org.junit.Test

class GridTest {
    @Test fun allTurnsPreserveHitTargetsAndScreenDirections() {
        for (rotation in 0..3) {
            val grid = Grid(3, 2, 340, 340, 20, rotation)
            assertEquals((4 - rotation) % 4, grid.turn)
            for (i in 0..5) {
                val r = grid.rect(i)
                assertEquals(i, grid.hit(r.x + 0.1f, r.y + 0.1f))
                assertEquals(i, grid.hit(r.x + r.size - 0.1f, r.y + r.size - 0.1f))
                for ((dx, dy) in listOf(1 to 0, 0 to 1, -1 to 0, 0 to -1)) {
                    val target = grid.hit(r.x + r.size * (0.5f + dx), r.y + r.size * (0.5f + dy))
                    assertEquals(target ?: i, grid.move(i, dx, dy))
                }
            }
            assertNull(grid.hit(grid.left - 0.1f, grid.top.toFloat()))
            assertNull(grid.hit((grid.left + grid.pixelWidth).toFloat(), grid.top.toFloat()))
        }
    }

    @Test fun phoneTurnsKeepCellsFixedOnGlassEvenOnATie() {
        for ((w, h) in listOf(13 to 9, 7 to 9, 9 to 9)) {
            val portrait = Grid(w, h, 360, 620, 16, 0)
            val right = Grid(w, h, 620, 360, 16, 1)
            val left = Grid(w, h, 620, 360, 16, 3)
            for (i in 0 until w * h) {
                val r = portrait.rect(i)
                val x = r.x + r.size / 2f
                val y = r.y + r.size / 2f
                assertEquals(i, right.hit(y, 360 - x))
                assertEquals(i, left.hit(620 - y, x))
                assertEquals(r.size, left.tile)
                assertEquals(r.size, right.tile)
            }
        }
    }

    @Test fun swipesCrossThinSliversAndSkipCornerNeighbors() {
        val grid = Grid(5, 5, 500, 500, 0, 0)
        val cells = mutableListOf<Int>()
        grid.trace(50f, 51f, 450f, 451f, cells::add)
        assertEquals(listOf(5, 6, 11, 12, 17, 18, 23, 24), cells)
        cells.clear()
        grid.trace(450f, 450f, -20f, -20f, cells::add)
        assertEquals(listOf(18, 12, 6, 0), cells)
        cells.clear()
        grid.trace(-10f, 50f, 600f, 50f, cells::add)
        assertEquals(listOf(0, 1, 2, 3, 4), cells)
    }

    @Test fun zoomKeepsFocalCellAndSnapsBackToFit() {
        val grid = Grid(13, 9, 360, 620, 16, 0)
        assertEquals(1, grid.turn)
        assertEquals(36, grid.tile)
        val zoom = grid.transform(110f, 140f, 0f, 0f, 8f)
        assertEquals(grid.hit(110f, 140f), zoom.hit(110f, 140f))
        assertEquals(4 * grid.tile, zoom.tile)
        assertSame(zoom, zoom.showing(zoom.hit(110f, 140f)!!))
        assertEquals(grid.tile, zoom.showing(zoom.index(8, 12)).tile)
        val fit = zoom.transform(10f, 20f, 100f, 100f, 0.1f)
        assertEquals(grid.rect(0), fit.rect(0))
    }
}
