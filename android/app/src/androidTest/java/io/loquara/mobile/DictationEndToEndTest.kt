package io.loquara.mobile

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.EditText
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.BySelector
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import androidx.test.uiautomator.Until
import io.loquara.mobile.dictation.OfferStep
import io.loquara.mobile.dictation.Phase
import java.io.File
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Goes from a fresh install to dictated text with the real model, which it downloads. A recording
 * stands in for the microphone. Pictures land in the app's files/pictures folder.
 */
@RunWith(AndroidJUnit4::class)
class DictationEndToEndTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val device = UiDevice.getInstance(instrumentation)
    private val context: Context = instrumentation.targetContext
    private val app = context.app

    @Before
    fun setUp() {
        device.wakeUp()
        shell("wm dismiss-keyguard")
        speak("en.wav")
    }

    @After
    fun nothing_blocks_the_screen_or_leaks() {
        // What is never closed is only noticed when its memory is taken back.
        Runtime.getRuntime().gc()
        Runtime.getRuntime().runFinalization()
        assertEquals("", StrictRunner.violations().joinToString("\n"))
    }

    @Test
    fun dictates_in_the_app_the_tile_and_the_keyboard() {
        open()
        tap(R.string.common_continue)
        app.packs.add(listOf("en", "pl"))
        app.introduction.finish()
        waitUntil(DOWNLOAD_MS) { app.packs.usableLanguages().size == 2 }

        app()
        tile()
        keyboard()
        arabicToEnglish()
        foreignNotification()
        foreignOffer()
        foreignAppCannotRecord()
    }

    private fun app() {
        tapDescription(R.string.record_start)
        finishAfterSpeaking(ENGLISH)
        assertNotNull(device.wait(Until.findObject(By.textContains("thousands of miles")), WAIT_MS))
        picture("app-english")

        speak("pl.wav")
        // The system clipboard preview slides in and must not cover the button.
        Thread.sleep(1_500)
        picture("clipboard-preview")
        tapDescription(R.string.record_start)
        waitUntil { app.dictation.state.value.phase == Phase.Recording }
        Thread.sleep(SPEECH_MS)
        picture("recording")
        tapDescription(R.string.record_finish)
        waitForNote(POLISH)
        assertEquals("pl", newest().language)
    }

    private fun tile() {
        speak("en.wav")
        val component = "${context.packageName}/io.loquara.mobile.dictation.DictationTileService"
        shell("cmd statusbar add-tile $component")
        context.startActivity(settings())
        assertTrue(device.wait(Until.hasObject(By.pkg(SETTINGS)), WAIT_MS))
        shell("cmd statusbar expand-settings")
        Thread.sleep(1_000)
        shell("cmd statusbar click-tile $component")
        waitUntil { app.dictation.state.value.phase == Phase.Recording }
        shell("cmd statusbar collapse")
        assertTrue("The current app stays open", device.wait(Until.hasObject(By.pkg(SETTINGS)), WAIT_MS))
        picture("tile")
        Thread.sleep(SPEECH_MS)
        shell("cmd statusbar expand-settings")
        shell("cmd statusbar click-tile $component")
        waitForNote(ENGLISH)
        shell("cmd statusbar collapse")
        assertTrue(device.wait(Until.hasObject(By.pkg(SETTINGS)), WAIT_MS))
    }

    private fun keyboard() {
        val ime = "${context.packageName}/.ime.LoquaraImeService"
        shell("ime enable $ime")
        shell("ime set $ime")
        val contact = Intent(Intent.ACTION_INSERT, Uri.parse("content://com.android.contacts/contacts"))
        context.startActivity(contact.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        val field = device.wait(Until.findObject(By.clazz(EditText::class.java)), WAIT_MS)
        field.click()
        tapDescription(R.string.record_start)
        Thread.sleep(SPEECH_MS)
        picture("keyboard")
        tapDescription(R.string.record_finish)
        waitForNote(ENGLISH)
        waitUntil { field().text.orEmpty().contains("thousands of miles") }
        picture("keyboard-inserted")

        val length = field().text.length
        tapDescription(R.string.keyboard_backspace)
        waitUntil { field().text.length == length - 1 }
        device.pressBack()
        field().click()
        Thread.sleep(1_000)
        assertEquals("The text is inserted once", length - 1, field().text.length)
        device.pressHome()
    }

    private fun arabicToEnglish() {
        app.packs.add(listOf("ar"))
        waitUntil(DOWNLOAD_MS) { app.packs.usableLanguages().contains("ar") }
        // Only Arabic and English are active so the switch tests the exact reported pair.
        app.packs.remove("pl")
        waitUntil { "pl" !in app.packs.usableLanguages() }
        speakConcatenated("ar.wav", "en.wav", silenceSeconds = 1)
        open()
        tapDescription(R.string.record_start)
        waitUntil { app.dictation.state.value.phase == Phase.Recording }
        Thread.sleep(AR_EN_MS)
        tapDescription(R.string.record_finish)
        waitUntil(60_000L) {
            app.dictation.state.value.phase == Phase.Idle && app.dictation.state.value.lastNote != null
        }
        val note = newest()
        assertTrue("Expected Arabic part in: ${note.text}", note.text.contains("القطار"))
        assertTrue("Expected English part in: ${note.text}", note.text.contains("thousands of miles"))
        assertTrue("Expected single space join, not blank line: ${note.text}", !note.text.contains("\n\n"))
        assertEquals("en", note.language)
        picture("arabic-to-english")
    }

    private fun foreignOffer() {
        speak("de.wav")
        open()
        tapDescription(R.string.record_start)
        waitUntil { app.dictation.state.value.phase == Phase.Recording }
        Thread.sleep(SPEECH_MS)
        tapDescription(R.string.record_finish)
        waitUntil(60_000L) { app.dictation.state.value.offer != null }
        assertEquals("de", app.dictation.state.value.offer!!.code)
        val heard = device.wait(Until.findObject(By.textContains("German")), WAIT_MS)
        val add = device.wait(Until.findObject(By.text(context.getString(R.string.foreign_yes))), WAIT_MS)
        val no = device.wait(Until.findObject(By.text(context.getString(R.string.foreign_no))), WAIT_MS)
        assertNotNull("Offer question is not visible on screen", heard)
        assertNotNull("Yes button is not visible on screen", add)
        assertNotNull("No button is not visible on screen", no)
        assertTrue("Offer question has no visible height", heard!!.visibleBounds.height() > 0)
        assertTrue("Add button has no visible height", add!!.visibleBounds.height() > 0)
        // Wait for Compose layout/fade to settle while keeping the system clipboard preview in view if present.
        Thread.sleep(600)
        picture("foreign-offer")

        // From the question to the corrected note, with the real download and the real model.
        device.findObject(By.text(context.getString(R.string.foreign_yes))).click()
        // The card of the work, not only its state: the question must have left the screen.
        assertTrue(device.wait(Until.hasObject(By.text(context.getString(R.string.common_cancel))), WAIT_MS))
        picture("foreign-working")
        waitUntil(DOWNLOAD_MS) { app.dictation.state.value.offer?.step is OfferStep.Done }
        assertTrue(device.wait(Until.hasObject(By.text(context.getString(R.string.common_copy))), WAIT_MS))
        Thread.sleep(600)
        picture("foreign-done")
        assertEquals("de", newest().language)
    }

    /** After the tile there is no screen of ours, so the question comes as a notification. */
    private fun foreignNotification() {
        speak("de.wav")
        val component = "${context.packageName}/io.loquara.mobile.dictation.DictationTileService"
        shell("cmd statusbar expand-settings")
        shell("cmd statusbar click-tile $component")
        waitUntil { app.dictation.state.value.phase == Phase.Recording }
        Thread.sleep(SPEECH_MS)
        shell("cmd statusbar click-tile $component")
        waitUntil(60_000L) { app.dictation.state.value.offer != null }
        shell("cmd statusbar collapse")
        shell("cmd statusbar expand-notifications")
        assertTrue(device.wait(Until.hasObject(By.text(context.getString(R.string.foreign_yes))), WAIT_MS))
        picture("foreign-notification")
        shell("cmd statusbar collapse")
        Thread.sleep(1_000)
    }

    private fun speakConcatenated(first: String, second: String, silenceSeconds: Int) {
        val header = instrumentation.context.assets.open(first).use { it.readBytes().copyOf(44) }
        val firstPcm = instrumentation.context.assets.open(first).use { it.readBytes().drop(44).toByteArray() }
        val silence = ByteArray(silenceSeconds * 16_000 * 2)
        val secondPcm = instrumentation.context.assets.open(second).use { it.readBytes().drop(44).toByteArray() }
        File(context.filesDir, "test.wav").outputStream().use { out ->
            out.write(header)
            out.write(firstPcm)
            out.write(silence)
            out.write(secondPcm)
        }
    }

    private fun foreignAppCannotRecord() {
        shell("am start -n ${context.packageName}/.MainActivity --ez dictate true -a io.loquara.mobile.START")
        Thread.sleep(2_000)
        assertEquals(Phase.Idle, app.dictation.state.value.phase)
        picture("notes")
    }

    private fun field(): UiObject2 = device.findObject(By.clazz(EditText::class.java))

    private fun finishAfterSpeaking(expected: String) {
        Thread.sleep(SPEECH_MS)
        tapDescription(R.string.record_finish)
        waitForNote(expected)
    }

    private fun newest() = app.notes.notes.value!!.first()

    private fun waitForNote(expected: String) {
        waitUntil { app.dictation.state.value.lastNote != null }
        assertTrue(newest().text, newest().text.contains(expected))
    }

    private fun speak(asset: String) = instrumentation.context.assets.open(asset).use { input ->
        File(context.filesDir, "test.wav").outputStream().use(input::copyTo)
    }

    private fun open() = context.startActivity(
        Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    )

    private fun settings() = Intent(android.provider.Settings.ACTION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

    private fun tap(text: Int) = tap(By.text(context.getString(text)))

    private fun tapDescription(text: Int) = tap(By.desc(context.getString(text)))

    private fun tap(what: BySelector) {
        val end = System.currentTimeMillis() + WAIT_MS
        var found: UiObject2? = null
        while (found == null && System.currentTimeMillis() < end) {
            // On a busy emulator news of a change can get lost, and the old screen would be searched for ever.
            instrumentation.uiAutomation.clearCache()
            found = device.wait(Until.findObject(what), 1_000)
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
                throw AssertionError("Timed out: ${app.dictation.state.value} ${app.packs.state.value}")
            }
            Thread.sleep(100)
        }
    }

    private fun picture(name: String) {
        val folder = File(context.getExternalFilesDir(null), "pictures").apply { mkdirs() }
        device.takeScreenshot(File(folder, "$name.png"))
    }

    private fun shell(command: String) = device.executeShellCommand(command)

    private companion object {
        const val SETTINGS = "com.android.settings"
        const val WAIT_MS = 15_000L
        const val DOWNLOAD_MS = 180_000L

        /** As long as the longer recording. */
        const val SPEECH_MS = 8_500L
        const val AR_EN_MS = 16_000L
        const val ENGLISH = "thousands of miles"
        const val POLISH = "biura podróży"
    }
}
