package io.loquara.mobile.dictation

import android.util.Log
import io.loquara.mobile.speech.Part
import io.loquara.mobile.speech.SoundAdvice
import io.loquara.mobile.speech.SpeechStream
import io.loquara.mobile.speech.Transcript
import java.io.IOException
import java.util.concurrent.CancellationException

/**
 * Turns a [Recording] into text, already while it is made. Reads the sound from its file and never more
 * than the recognition can take, so it may fall behind without filling the memory. When the recognition
 * fails, it goes on after the last finished part.
 */
class Take(
    val recording: Recording,
    /** With the language of the text so far, null at the beginning. */
    private val open: (language: String?) -> SpeechStream,
    private val report: (Take, phrases: List<String>, tentative: String, advice: SoundAdvice?) -> Unit,
    private val fromStart: Boolean = false
) {
    private var stream: SpeechStream? = null

    /** The first sample of the stream, and the first one that it has not got yet. */
    private var start = 0L
    private var next = 0L

    /** What was finished before the stream, whose own text begins after it. */
    private var before = emptyList<Part>()
    private var phrases = emptyList<String>()
    private var failures = 0
    private val piece = ShortArray(PIECE)
    private var thread: Thread? = null

    @Volatile
    private var isOver = false

    @Volatile
    private var isCancelled = false

    /** Follows the recording on a thread of its own until [finish] or [cancel]. */
    fun start() {
        thread = Thread(::follow, "loquara-take").also { it.start() }
    }

    private fun follow() {
        while (!isOver) {
            // Whoever finishes tries once more.
            if (failures >= MAX_FAILURES) return
            try {
                if (!hear()) recording.await(next, IDLE_MS)
            } catch (e: IllegalStateException) {
                onFailure(e)
            } catch (e: IOException) {
                onFailure(e)
            }
        }
    }

    private fun onFailure(cause: Exception) {
        Log.w("Loquara", "The recognition failed and starts again", cause)
        failures++
        closeStream()
    }

    /** Passes on the next piece of sound. Returns false when there is none. */
    fun hear(): Boolean {
        val stream = stream ?: openStream()
        val count = recording.read(next, piece)
        next += count
        var waiting = push(stream, FloatArray(count) { piece[it] / Recorder.FULL_SCALE })
        while (waiting > MAX_WAITING && !isCancelled) {
            Thread.sleep(BUSY_MS)
            waiting = push(stream, FloatArray(0))
        }
        return count > 0
    }

    private fun openStream(): SpeechStream {
        before = if (fromStart) emptyList() else recording.parts
        val last = before.lastOrNull()
        start = last?.end ?: 0
        next = start
        phrases = before.map { it.text }
        return open(last?.language).also { stream = it }
    }

    /** Returns how many seconds of sound still wait in the memory. */
    private fun push(stream: SpeechStream, samples: FloatArray): Float {
        val update = stream.push(samples)
        for (part in update.parts) {
            recording.add(part.copy(end = start + part.end))
            failures = 0
        }
        if (update.phrases.isNotEmpty()) phrases = phrases + update.phrases
        report(this, phrases, update.tentative, update.advice)
        return update.waiting
    }

    /**
     * The recording is complete. Blocks until its text is, too.
     *
     * @throws IllegalStateException when the recognition fails again and again
     * @throws CancellationException after [cancel]
     */
    fun finish(): Transcript {
        stop()
        failures = 0
        while (true) {
            try {
                while (!isCancelled && hear()) Unit
                if (isCancelled) throw CancellationException()
                val rest = checkNotNull(stream).finish()
                val parts = before + Part(rest.text.trim(), rest.language, recording.size)
                val spoken = parts.filter { it.text.isNotEmpty() }
                val text = buildString {
                    var continues = false
                    for (part in spoken) {
                        if (isNotEmpty()) append(if (continues) " " else "\n\n")
                        append(part.text)
                        continues = part.continues
                    }
                }
                return Transcript(text, spoken.lastOrNull()?.language.orEmpty())
            } catch (e: CancellationException) {
                throw e
            } catch (e: IllegalStateException) {
                onFailure(e)
                if (failures >= MAX_FAILURES) throw e
            } catch (e: IOException) {
                onFailure(e)
                if (failures >= MAX_FAILURES) throw IllegalStateException(e)
            } finally {
                closeStream()
            }
        }
    }

    /** Ends the recognition, which blocks for a moment. [finish] on another thread fails. */
    fun cancel() {
        isCancelled = true
        if (thread == null) return
        stop()
        closeStream()
    }

    private fun stop() {
        isOver = true
        thread?.join()
        thread = null
    }

    private fun closeStream() {
        stream?.close()
        stream = null
    }

    private companion object {
        /** A tenth of a second. While somebody speaks, less is there at a time. */
        const val PIECE = Dictation.SAMPLE_RATE / 10

        /** Seconds of sound that may wait in the memory, 64 KB each. */
        const val MAX_WAITING = 5f
        const val BUSY_MS = 20L

        /** Whoever finishes does not wait longer than that. */
        const val IDLE_MS = 50L
        const val MAX_FAILURES = 2
    }
}
