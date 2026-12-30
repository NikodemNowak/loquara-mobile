package io.loquara.mobile.dictation

import android.annotation.SuppressLint
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.util.Log
import kotlin.math.sqrt

/** Where samples come from: 16 kHz mono, 16 bit. */
interface AudioSource : AutoCloseable {
    /** Blocks until some samples are there. Returns their number, or a negative error code. */
    fun read(buffer: ShortArray): Int
}

/** Throws [IllegalStateException] when the microphone cannot be opened. */
class Microphone : AudioSource {
    private val record = open()

    // The service checks the permission before it gets here.
    @SuppressLint("MissingPermission")
    private fun open(): AudioRecord {
        val minBytes = AudioRecord.getMinBufferSize(
            Dictation.SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        val opened = AudioRecord(
            MediaRecorder.AudioSource.VOICE_RECOGNITION,
            Dictation.SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
            minBytes.coerceAtLeast(Dictation.SAMPLE_RATE)
        )
        try {
            opened.startRecording()
            check(opened.recordingState == AudioRecord.RECORDSTATE_RECORDING) { "The microphone did not start" }
        } catch (e: IllegalStateException) {
            opened.release()
            throw e
        }
        return opened
    }

    override fun read(buffer: ShortArray): Int = record.read(buffer, 0, buffer.size)

    override fun close() {
        runCatching { record.stop() }
        record.release()
    }
}

/** Collects samples on its own thread until [stop], the length limit or an error. */
class Recorder(
    private val source: AudioSource,
    private val onLevel: (Float) -> Unit,
    private val onEnd: (End) -> Unit
) {
    /** Why recording ended without [stop]. */
    enum class End { LimitReached, SourceFailed }

    private val chunks = ArrayList<ShortArray>()

    @Volatile
    private var running = true

    private val thread = Thread(::run, "loquara-recorder")

    fun start() = thread.start()

    /** Blocks for a moment. Returns what was recorded, from -1 to 1. */
    fun stop(): FloatArray {
        running = false
        thread.join()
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
        if (end != null && running) onEnd(end)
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
            onLevel(loudness(chunk))
            total += count
            if (total >= MAX_SAMPLES) return End.LimitReached
        }
        return null
    }

    companion object {
        private const val CHUNK = 1024
        private const val FULL_SCALE = 32768f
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
