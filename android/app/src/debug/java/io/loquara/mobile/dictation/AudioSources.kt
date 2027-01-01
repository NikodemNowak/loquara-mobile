package io.loquara.mobile.dictation

import android.content.Context
import io.loquara.mobile.settings.MicrophoneChoice
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.ShortBuffer

/**
 * Emulators hear nothing, so tests can put a recording at files/test.wav instead. With a number in files/test.speed
 * it is repeated, so many times as fast as speech. With 0 there it is repeated in place of what the microphone hears.
 */
fun openAudioSource(context: Context, choice: MicrophoneChoice): AudioSource {
    val recording = File(context.filesDir, "test.wav")
    if (!recording.isFile) return Microphone(context, choice)
    val speed = File(context.filesDir, "test.speed").takeIf(File::isFile)?.readText()?.trim()?.toInt()
    return when (speed) {
        null -> WavSource(readWav(recording))
        0 -> DubbedMicrophone(Microphone(context, choice), RepeatedWav(readWav(recording)))
        else -> WavSource(readWav(recording), speed, RepeatedWav(readWav(recording)))
    }
}

private const val WAV_HEADER = 44

private fun readWav(file: File): ShortBuffer = file.readBytes().let { bytes ->
    ByteBuffer.wrap(bytes, WAV_HEADER, bytes.size - WAV_HEADER).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
}

/** Plays 16 kHz mono, once and then silence unless [repeated]. */
private class WavSource(
    private val samples: ShortBuffer,
    private val speed: Int = 1,
    private val repeated: RepeatedWav? = null
) : AudioSource {
    private val start = System.nanoTime()
    private var played = 0L

    override fun read(buffer: ShortArray): Int {
        played += buffer.size
        val due = start + played * 1_000_000_000L / (Dictation.SAMPLE_RATE * speed)
        ((due - System.nanoTime()) / 1_000_000).takeIf { it > 0 }?.let(Thread::sleep)
        if (repeated != null) {
            repeated.fill(buffer, buffer.size)
        } else {
            buffer.fill(0)
            samples.get(buffer, 0, minOf(buffer.size, samples.remaining()))
        }
        return buffer.size
    }

    override fun close() = Unit
}

/** Opens the real microphone and keeps its pace, but says something. */
private class DubbedMicrophone(private val microphone: AudioSource, private val voice: RepeatedWav) :
    AudioSource by microphone {
    override fun read(buffer: ShortArray): Int = microphone.read(buffer).also { if (it > 0) voice.fill(buffer, it) }
}

/** With a pause after each time. */
private class RepeatedWav(private val samples: ShortBuffer) {
    private val length = samples.remaining() + 3 * Dictation.SAMPLE_RATE / 2
    private var position = 0

    fun fill(buffer: ShortArray, count: Int) {
        for (index in 0 until count) {
            buffer[index] = if (position < samples.limit()) samples.get(position) else (-24..24).random().toShort()
            position = minOf(position + 1, length)
        }
    }
}
