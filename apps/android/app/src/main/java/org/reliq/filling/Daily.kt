package org.reliq.filling

import uniffi.filling_native.DailyStatus
import java.util.Locale

internal fun dailyTime(ms: ULong): String {
    val centiseconds = (ms / 10u).toLong()
    return String.format(Locale.ROOT, "%d:%02d.%02d", centiseconds / 6000, centiseconds / 100 % 60, centiseconds % 100)
}

internal fun DailyStatus.label() = (if (practice) "Practice " else "Daily ") + dailyTime(elapsedMs) + when {
    assisted -> " · Assisted"
    completed -> " · Complete"
    else -> ""
}
