package io.loquara.mobile.dictation

import android.util.Log
import kotlin.math.sqrt

/** Where samples come from: 16 kHz mono, 16 bit. */
interface AudioSource : AutoCloseable {
    /** Blocks until some samples are there. Returns their number, or a negative error code. */
    fun read(buffer: ShortArray): Int
}

/** Collects samples on its own thread until [stop], the length limit or an error. */
class Recorder(
    private val source: AudioSource,
    /** Gets every new piece of sound, on the thread of the recorder. */
    private val onSound: (ShortArray) -> Unit,
    private val onEnd: (Recorder, End) -> Unit
) {
    /** Why recording ended without [stop]. */
    enum class End { LimitReached, SourceFailed }

    private val chunks = ArrayList<ShortArray>()

    @Volatile
    private var running = true

    private val thread = Thread(::run, "loquara-recorder")

    fun start() = thread.start()

    /** Blocks for a moment. Releases the microphone and keeps the sound for [stop]. */
    fun halt() {
        running = false
        thread.join()
    }

    /** Only after [halt]. */
    val durationMs get() = chunks.sumOf { it.size } * 1000L / Dictation.SAMPLE_RATE

    /** Blocks for a moment. Returns what was recorded, from -1 to 1. */
    fun stop(): FloatArray {
        halt()
        val samples = FloatArray(chunks.sumOf { it.size })
        var next = 0
        for (chunk in chunks) for (sample in chunk) samples[next++] = sample / FULL_SCALE
        chunks.clear()
        return samples
    }

    private fun run() {
        val end = try {
            source.use { record() }
        } catch (e: IllegalStateException) {
            Log.e("Loquara", "Recording failed", e)
            End.SourceFailed
        }
        if (end != null && running) onEnd(this, end)
    }

    private fun record(): End? {
        val buffer = ShortArray(CHUNK)
        var total = 0
        while (running) {
            val count = source.read(buffer)
            if (count < 0) return End.SourceFailed
            if (count == 0) {
                Thread.sleep(EMPTY_READ_PAUSE_MS)
                continue
            }
            val chunk = buffer.copyOf(count)
            chunks += chunk
            onSound(chunk)
            total += count
            if (total >= MAX_SAMPLES) return End.LimitReached
        }
        return null
    }

    companion object {
        /** About 30 pieces a second, enough for a wave that follows the voice. */
        private const val CHUNK = 512
        const val FULL_SCALE = 32768f
        private const val EMPTY_READ_PAUSE_MS = 10L
        private const val MAX_MINUTES = 10
        private const val MAX_SAMPLES = Dictation.SAMPLE_RATE * 60 * MAX_MINUTES

        /** From 0 (silence) to 1. The square root lifts quiet speech, closer to how loud it seems. */
        fun loudness(samples: ShortArray): Float {
            if (samples.isEmpty()) return 0f
            val energy = samples.sumOf { sample -> (sample / FULL_SCALE).let { (it * it).toDouble() } }
            return sqrt(sqrt(energy / samples.size) * 4).toFloat().coerceIn(0f, 1f)
        }
    }
}
