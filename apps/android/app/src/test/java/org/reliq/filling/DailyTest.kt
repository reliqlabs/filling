package org.reliq.filling

import org.junit.Assert.assertEquals
import org.junit.Test
import uniffi.filling_native.DailyStatus

class DailyTest {
    @Test fun clockTruncatesBeforeMinuteRolloverAndNeverWrapsHours() {
        assertEquals("0:00.00", dailyTime(9u))
        assertEquals("0:59.99", dailyTime(59_999u))
        assertEquals("1:00.00", dailyTime(60_000u))
        assertEquals("60:01.02", dailyTime(3_601_029u))
    }

    @Test fun assistedTakesPrecedenceOverComplete() {
        val completed = DailyStatus("2026-01-01", 98_430u, false, true, false, false)
        assertEquals("Daily 1:38.43 · Complete", completed.label())
        assertEquals("Daily 1:38.43 · Assisted", completed.copy(assisted = true).label())
        assertEquals("Practice 1:38.43 · Complete", completed.copy(practice = true).label())
    }
}
