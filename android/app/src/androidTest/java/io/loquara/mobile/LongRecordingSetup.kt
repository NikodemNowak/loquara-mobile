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
            // An emulator is not online from the first moment.
            Thread.sleep(2_000)
            app.packs.downloadMissing()
        }
        File(context.filesDir, "test.speed").writeText(speed!!)
        instrumentation.context.assets.open("pl.wav").use { input ->
            File(context.filesDir, "test.wav").outputStream().use(input::copyTo)
        }
    }

    private companion object {
        const val DOWNLOAD_MS = 600_000L
    }
}
