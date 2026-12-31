package io.loquara.mobile.dictation

import android.content.Context
import io.loquara.mobile.settings.MicrophoneChoice
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Emulators have no usable microphone, so tests can put a recording at files/test.wav instead. */
fun openAudioSource(context: Context, choice: MicrophoneChoice): AudioSource {
    val recording = File(context.filesDir, "test.wav")
    return if (recording.isFile) WavSource(recording) else Microphone(context, choice)
}

/** Plays a 16 kHz mono PCM file at normal speed, then silence. */
private class WavSource(file: File) : AudioSource {
    private val samples = file.readBytes().let { bytes ->
        ByteBuffer.wrap(bytes, WAV_HEADER, bytes.size - WAV_HEADER).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
    }

    override fun read(buffer: ShortArray): Int {
        Thread.sleep(buffer.size * 1000L / Dictation.SAMPLE_RATE)
        buffer.fill(0)
        samples.get(buffer, 0, minOf(buffer.size, samples.remaining()))
        return buffer.size
    }

    override fun close() = Unit

    private companion object {
        const val WAV_HEADER = 44
    }
}
