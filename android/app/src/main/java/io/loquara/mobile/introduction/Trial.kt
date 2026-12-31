package io.loquara.mobile.introduction

import io.loquara.mobile.dictation.DictationError
import io.loquara.mobile.dictation.DictationState
import io.loquara.mobile.dictation.Phase
import io.loquara.mobile.speech.Download
import kotlin.math.ceil

/** What the last step of the introduction shows. */
enum class Trial {
    /** The user skipped the languages. */
    NoLanguage,

    /** The model is still on its way. */
    Waiting,

    /** Only the settings of the phone can allow the microphone now. */
    Refused,
    Ready,
    Speaking,
    Writing,
    Done;

    companion object {
        /** @param earlierNote made before this step, perhaps with the keyboard */
        fun of(state: DictationState, isReady: Boolean, hasLanguage: Boolean, earlierNote: Long? = null): Trial = when {
            state.phase == Phase.Recording -> Speaking
            state.phase == Phase.Transcribing -> Writing
            state.lastNote != null && state.lastNote.id != earlierNote -> Done
            !hasLanguage -> NoLanguage
            !isReady -> Waiting
            state.error == DictationError.MicrophoneDenied -> Refused
            else -> Ready
        }
    }
}

/**
 * How long a download still takes, from how fast it was so far.
 *
 * @property seconds null until it can be told
 */
data class WaitEstimate(val seconds: Double? = null, private val start: Start? = null) {
    data class Start(val at: Long, val done: Long, val total: Long)

    /** @param now in milliseconds */
    fun follow(download: Download?, now: Long): WaitEstimate {
        if (download !is Download.Running) return WaitEstimate()
        if (start == null || start.total != download.total || start.done > download.done) {
            return WaitEstimate(start = Start(now, download.done, download.total))
        }
        val passed = (now - start.at) / 1000.0
        if (passed < PATIENCE_S || download.done == start.done) return this
        return copy(seconds = (download.total - download.done) * passed / (download.done - start.done))
    }

    /** Null for less than a minute, or when [seconds] is not known. */
    val minutes: Int? get() = seconds?.takeIf { it >= ALMOST_A_MINUTE_S }?.let { ceil(it / 60).toInt() }

    private companion object {
        const val PATIENCE_S = 2.0
        const val ALMOST_A_MINUTE_S = 55.0
    }
}
