package io.loquara.mobile

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.util.Log
import android.widget.EditText
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.BySelector
import androidx.test.uiautomator.Configurator
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import androidx.test.uiautomator.Until
import io.loquara.mobile.dictation.Phase
import java.io.File
import kotlin.concurrent.thread
import org.junit.Assert.assertNotNull
import org.junit.Test
import org.junit.runner.RunWith

/** Records the film for Google Play that shows why dictation needs the microphone in the background. */
@RunWith(AndroidJUnit4::class)
class FilmTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val device = UiDevice.getInstance(instrumentation)
    private val context: Context = instrumentation.targetContext
    private val app = context.app

    @Test
    fun film() {
        Configurator.getInstance().waitForIdleTimeout = 0
        device.wakeUp()
        shell("wm dismiss-keyguard")
        instrumentation.context.assets.open("en.wav").use { input ->
            File(context.filesDir, "test.wav").outputStream().use(input::copyTo)
        }
        // The real microphone is opened, and a recording takes the place of what it hears.
        File(context.filesDir, "test.speed").writeText("0")
        open()
        tap(By.text(context.getString(R.string.common_continue)))
        app.packs.add(listOf("en"))
        app.introduction.finish()
        waitUntil(180_000) { app.packs.usableLanguages().size == 1 }
        shell("device_config put systemui clipboard_overlay_enabled false")
        shell("settings put secure show_ime_with_hard_keyboard 1")
        shell("cmd statusbar add-tile $TILE")
        // Once before the film, as the first start of another app shows its welcome.
        other()
        picture("other")
        shell("ime enable $IME")
        shell("ime set $IME")
        shell("cmd statusbar expand-notifications")
        device.wait(Until.findObject(By.text("Clear all")), 3_000)?.click()
        pause(1_000)
        shell("cmd statusbar collapse")
        device.pressHome()
        pause(3_000)

        val film = thread { shell("screenrecord --bit-rate 16000000 --time-limit 170 /sdcard/film.mp4") }
        pause(1_500)
        mark("start")
        try {
            app()
            tile()
            keyboard()
            mark("end")
            shell("cmd statusbar expand-notifications")
            pause(2_500)
        } finally {
            shell("pkill -2 screenrecord")
            film.join(10_000)
        }
    }

    private fun app() {
        open()
        pause(2_000)
        mark("app")
        val button = device.wait(Until.findObject(By.desc(context.getString(R.string.record_start))), WAIT_MS).visibleCenter
        device.click(button.x, button.y)
        speak("app")
        device.click(button.x, button.y)
        mark("done-app")
        waitForNote()
        pause(3_000)
    }

    private fun tile() {
        closePreview()
        mark("tile")
        other()
        pause(1_500)
        shell("cmd statusbar expand-settings")
        pause(2_000)
        picture("panel")
        val label = context.getString(R.string.tile_label)
        val tile = device.findObject(By.descContains(label).pkg(SYSTEM)) ?: device.findObject(By.text(label).pkg(SYSTEM))
        if (tile != null) tile.click() else shell("cmd statusbar click-tile $TILE")
        waitUntil { app.dictation.state.value.phase == Phase.Recording }
        mark("speech-tile")
        shell("cmd statusbar collapse")
        pause(4_000)
        mark("notification")
        shell("cmd statusbar expand-notifications")
        pause(4_000)
        picture("notification")
        tap(By.text(context.getString(R.string.record_finish)).pkg(SYSTEM))
        waitForNote()
        shell("cmd statusbar collapse")
        pause(2_000)
        closePreview()
        mark("paste")
        picture("before-paste")
        field().click()
        pause(1_500)
        field().longClick()
        pause(1_000)
        picture("paste")
        tap(By.text("Paste"))
        pause(2_500)
    }

    /** What was copied is shown over the text field. */
    private fun closePreview() {
        pause(8_000)
    }

    private fun keyboard() {
        mark("keyboard")
        picture("keyboard")
        tap(By.desc(context.getString(R.string.record_start)))
        speak("keyboard")
        tap(By.desc(context.getString(R.string.record_finish)))
        waitForNote()
        pause(3_500)
        picture("end")
    }

    private fun speak(where: String) {
        waitUntil { app.dictation.state.value.phase == Phase.Recording }
        mark("speech-$where")
        pause(7_200)
    }

    private fun other() {
        val message = Intent(Intent.ACTION_SENDTO, Uri.parse("smsto:5550100"))
        runCatching { context.startActivity(message.addFlags(FLAGS)) }
        if (device.wait(Until.hasObject(By.clazz(EditText::class.java)), 15_000)) return
        picture("no-messages")
        val contact = Intent(Intent.ACTION_INSERT, Uri.parse("content://com.android.contacts/contacts"))
        context.startActivity(contact.addFlags(FLAGS))
        assertNotNull(device.wait(Until.findObject(By.clazz(EditText::class.java)), WAIT_MS))
    }

    private fun field(): UiObject2 {
        val end = System.currentTimeMillis() + WAIT_MS
        while (System.currentTimeMillis() < end) {
            instrumentation.uiAutomation.clearCache()
            device.wait(Until.findObject(By.clazz(EditText::class.java)), 500)?.let { return it }
        }
        picture("no-field")
        throw AssertionError("No text field")
    }

    private fun waitForNote() = waitUntil { app.dictation.state.value.lastNote != null }

    private fun open() = context.startActivity(
        Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    )

    private fun tap(what: BySelector) {
        val end = System.currentTimeMillis() + WAIT_MS
        var found: UiObject2? = null
        while (found == null && System.currentTimeMillis() < end) {
            instrumentation.uiAutomation.clearCache()
            found = device.wait(Until.findObject(what), 500)
        }
        if (found == null) picture("missing")
        assertNotNull("$what is not on the screen", found)
        found!!.click()
    }

    private fun waitUntil(timeout: Long = WAIT_MS, condition: () -> Boolean) {
        val end = System.currentTimeMillis() + timeout
        while (!condition()) {
            if (System.currentTimeMillis() > end) {
                picture("timeout")
                throw AssertionError("Timed out: ${app.dictation.state.value}")
            }
            Thread.sleep(50)
        }
    }

    private fun mark(name: String) {
        Log.i("Film", "$name ${System.currentTimeMillis()}")
    }

    private fun picture(name: String) {
        val folder = File(context.getExternalFilesDir(null), "pictures").apply { mkdirs() }
        device.takeScreenshot(File(folder, "$name.png"))
    }

    private fun pause(time: Long) = Thread.sleep(time)

    private fun shell(command: String) = device.executeShellCommand(command)

    private companion object {
        const val SYSTEM = "com.android.systemui"
        const val TILE = "io.loquara.mobile/io.loquara.mobile.dictation.DictationTileService"
        const val IME = "io.loquara.mobile/.ime.LoquaraImeService"
        const val FLAGS = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK
        const val WAIT_MS = 20_000L
    }
}
