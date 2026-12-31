package io.loquara.mobile.dictation

import android.util.Log
import io.loquara.mobile.speech.SoundAdvice
import io.loquara.mobile.speech.SpeechStream
import io.loquara.mobile.speech.Transcript

/**
 * Words of a recording while it is made. A failure here costs nothing but the preview, because the whole
 * recording can still be recognized at its end. Used from one thread at a time.
 */
class LiveText(
    private val open: () -> SpeechStream,
    private val report: (LiveText, phrases: List<String>, tentative: String, advice: SoundAdvice?) -> Unit
) : AutoCloseable {
    private var stream: SpeechStream? = null
    private var isOver = false
    private var phrases = emptyList<String>()

    fun hear(samples: ShortArray) {
        if (isOver) return
        try {
            val stream = stream ?: open().also { stream = it }
            val update = stream.push(FloatArray(samples.size) { samples[it] / Recorder.FULL_SCALE })
            if (update.phrases.isNotEmpty()) phrases = phrases + update.phrases
            report(this, phrases, update.tentative, update.advice)
        } catch (e: IllegalStateException) {
            Log.w("Loquara", "No words while speaking", e)
            close()
        }
    }

    /** Blocks. The whole text, or null after a failure. */
    fun finish(): Transcript? = try {
        stream?.finish()
    } catch (e: IllegalStateException) {
        Log.w("Loquara", "The words could not be finished", e)
        null
    } finally {
        close()
    }

    override fun close() {
        isOver = true
        stream?.close()
        stream = null
    }
}
