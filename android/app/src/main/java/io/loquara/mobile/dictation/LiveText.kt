package io.loquara.mobile.dictation

import android.util.Log
import io.loquara.mobile.speech.SoundAdvice
import io.loquara.mobile.speech.SpeechStream

/**
 * Words of a recording while it is made. Only for the eyes: the note is recognized from the whole
 * recording at its end, so a failure here costs nothing but the preview. Used from one thread at a time.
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

    override fun close() {
        isOver = true
        stream?.close()
        stream = null
    }
}
