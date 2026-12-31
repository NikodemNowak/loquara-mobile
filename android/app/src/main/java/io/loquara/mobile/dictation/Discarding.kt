package io.loquara.mobile.dictation

import android.content.Context
import android.os.Build
import android.view.accessibility.AccessibilityManager

/** What becomes of a dictation the user throws away. A long one can be brought back for a moment. */
object Discarding {
    /** Anything shorter was a slip. It leaves without a word. */
    const val WORTH_RESTORING_MS = 5_000L
    const val RESTORABLE_MS = 8_000L

    /** Finding the button takes longer by ear. */
    const val RESTORABLE_BY_EAR_MS = 20_000L

    fun canRestore(recordedMs: Long) = recordedMs >= WORTH_RESTORING_MS

    fun timeToRestore(context: Context): Long {
        val accessibility = context.getSystemService(AccessibilityManager::class.java)
        val time = if (accessibility.isTouchExplorationEnabled) RESTORABLE_BY_EAR_MS else RESTORABLE_MS
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return time
        val content = AccessibilityManager.FLAG_CONTENT_TEXT or AccessibilityManager.FLAG_CONTENT_CONTROLS
        return maxOf(time, accessibility.getRecommendedTimeoutMillis(time.toInt(), content).toLong())
    }
}
