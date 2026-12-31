package io.loquara.mobile

import android.content.Context
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import org.junit.Assume.assumeNotNull
import org.junit.Test
import org.junit.runner.RunWith

/** Not a test: prepares the app for tools/android_long.sh, which runs it without a test around it. */
@RunWith(AndroidJUnit4::class)
class LongRecordingSetup {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context: Context = instrumentation.targetContext
    private val app = context.app

    @Test
    fun speaksForHours() {
        val speed = InstrumentationRegistry.getArguments().getString("speed")
        assumeNotNull(speed)
        app.packs.add(listOf("en", "pl"))
        app.settings.update { it.copy(onboarded = true) }
        val end = System.currentTimeMillis() + DOWNLOAD_MS
        while (app.packs.usableLanguages().size < 2) {
            check(System.currentTimeMillis() < end) { "No languages: ${app.packs.state.value}" }
            Thread.sleep(100)
        }
        File(context.filesDir, "test.speed").writeText(speed!!)
        val (polish, english) = listOf("pl.wav", "en.wav").map { name ->
            instrumentation.context.assets.open(name).use { it.readBytes() }
        }
        val pause = ByteArray(PAUSE_BYTES)
        File(context.filesDir, "test.wav")
            .writeBytes(polish + pause + english.copyOfRange(WAV_HEADER, english.size))
    }

    private companion object {
        const val DOWNLOAD_MS = 180_000L
        const val WAV_HEADER = 44

        /** One and a half seconds. */
        const val PAUSE_BYTES = 48_000
    }
}
