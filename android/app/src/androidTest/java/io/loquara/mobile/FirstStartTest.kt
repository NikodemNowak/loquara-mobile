package io.loquara.mobile

import android.Manifest
import android.content.Context
import android.content.Intent
import android.os.ParcelFileDescriptor
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.BySelector
import androidx.test.uiautomator.Direction
import androidx.test.uiautomator.StaleObjectException
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import io.loquara.mobile.introduction.Step
import io.loquara.mobile.introduction.Trial
import io.loquara.mobile.speech.Download
import io.loquara.mobile.speech.DownloadFailure
import java.io.File
import java.util.regex.Pattern
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Goes through the first start of an app that was just installed, also when things go wrong.
 * tools/android_first_start.sh runs every test on its own with empty data, and slows the internet
 * down. A recording stands in for the microphone.
 */
@RunWith(AndroidJUnit4::class)
class FirstStartTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val device = UiDevice.getInstance(instrumentation)
    private val context: Context = instrumentation.targetContext
    private val app = context.app
    private val look = InstrumentationRegistry.getArguments().getString("look", "en")
    private val isPolish = context.resources.configuration.locales[0].language == "pl"

    @Before
    fun setUp() {
        device.wakeUp()
        shell("wm dismiss-keyguard")
        speak(if (isPolish) "pl.wav" else "en.wav")
    }

    @Test
    fun from_the_first_screen_to_the_first_words() {
        network("slow")
        open()
        expect(R.string.onboarding_title)
        picture("1-welcome")
        tap(R.string.common_continue)
        expect(R.string.onboarding_languages_title)
        picture("2-languages")
        startDownload()
        expect(R.string.onboarding_microphone_title)
        Thread.sleep(1_500)
        picture("3-microphone")
        tap(R.string.common_continue)
        assertNotNull(device.wait(Until.findObject(ALLOW), WAIT_MS))
        picture("3-microphone-asked")
        allow()
        expect(R.string.onboarding_keyboard_title)
        Thread.sleep(500)
        picture("4-keyboard")
        tap(R.string.onboarding_later)
        expect(R.string.onboarding_android_tile_title)
        Thread.sleep(500)
        picture("5-tile")
        tap(R.string.common_continue)
        expect(R.string.onboarding_wait_title)
        Thread.sleep(4_000)
        picture("6-waiting")
        network("on")
        expect(R.string.onboarding_try_title, DOWNLOAD_MS)
        Thread.sleep(500)
        picture("7-ready")
        tapDescription(R.string.record_start)
        Thread.sleep(SPEECH_MS - 3_000)
        picture("8-speaking")
        Thread.sleep(3_000)
        tapDescription(R.string.record_finish)
        expect(R.string.onboarding_try_done_title, 60_000)
        val spoken = if (isPolish) "biura podróży" else "thousands of miles"
        assertTrue(newest(), newest().contains(spoken))
        Thread.sleep(1_500)
        picture("9-done")
        tap(R.string.record_finish)
        assertNotNull(device.wait(Until.findObject(By.descContains(spoken)), 1_000) ?: find(By.textContains(spoken)))
        waitUntil(WAIT_MS) { app.introduction.step == null }
        picture("10-notes")
    }

    @Test
    fun is_not_shown_again_until_asked_for() {
        assertNull(app.introduction.step)
        open()
        tapDescription(R.string.settings_title)
        val again = By.text(context.getString(R.string.settings_introduction))
        var turns = 0
        while (!device.hasObject(again) && turns++ < 6) {
            device.findObject(By.scrollable(true)).scroll(Direction.DOWN, 0.8f)
        }
        tap(again)
        expect(R.string.onboarding_title)
        tap(R.string.common_continue)
        expect(R.string.onboarding_languages_title)
        // Everything is there already, and the microphone is allowed.
        tap(R.string.common_continue)
        expect(R.string.onboarding_keyboard_title)
        device.pressBack()
        expect(R.string.onboarding_languages_title)
        tap(R.string.common_continue)
        tap(R.string.onboarding_later)
        tap(R.string.common_continue)
        expect(R.string.onboarding_try_title)
        tap(R.string.onboarding_later)
        waitUntil(WAIT_MS) { app.introduction.step == null }
    }

    @Test
    fun closed_in_the_middle_of_a_download() {
        network("slow")
        open()
        tap(R.string.common_continue)
        startDownload()
        tap(R.string.common_continue)
        allow()
        expect(R.string.onboarding_keyboard_title)
        waitForPercent(15)
        // The app is stopped as soon as this returns.
    }

    /** After [closed_in_the_middle_of_a_download], with its data. */
    @Test
    fun goes_on_after_it_was_closed() {
        val kept = partial()
        assertTrue("$kept bytes are kept", kept > 1_000_000)
        assertEquals(Step.Keyboard, app.introduction.step)
        open()
        expect(R.string.onboarding_keyboard_title)
        val percent = waitForPercent(1)
        println("FIRST: closed with $kept bytes, went on at $percent%")
        assertTrue("began anew at $percent%", percent >= 14)
        picture("closed-went-on")
        network("on")
        waitUntil(DOWNLOAD_MS) { app.packs.usableLanguages().isNotEmpty() }
    }

    @Test
    fun loses_the_internet_and_goes_on_by_itself() {
        network("slow")
        shell("cmd connectivity airplane-mode enable")
        Thread.sleep(3_000)
        open()
        tap(R.string.common_continue)
        startDownload()
        tap(R.string.common_continue)
        allow()
        expect(R.string.error_network, 60_000)
        picture("offline-keyboard")
        tap(R.string.onboarding_later)
        tap(R.string.common_continue)
        expect(R.string.onboarding_wait_stopped_title, 60_000)
        picture("offline-trial")

        shell("cmd connectivity airplane-mode disable")
        val percent = waitForPercent(20)
        shell("cmd connectivity airplane-mode enable")
        waitUntil(90_000) { Download.Failed(DownloadFailure.Network) in app.packs.state.value.downloads.values }
        picture("lost-half-way")
        shell("cmd connectivity airplane-mode disable")
        val later = waitForPercent(1)
        println("FIRST: lost at $percent%, went on at $later%")
        assertTrue("began anew at $later%", later >= percent)
        network("on")
        expect(R.string.onboarding_try_title, DOWNLOAD_MS)
    }

    @Test
    fun has_a_full_disk() {
        val free = shell("df -k /data/local/tmp").trim().lines().last().split(Regex("\\s+"))[3].toLong()
        shell("fallocate -l ${(free - 12_000) * 1024} /data/local/tmp/filler")
        println("FIRST: " + shell("df -k /data/local/tmp"))
        open()
        tap(R.string.common_continue)
        startDownload()
        tap(R.string.common_continue)
        allow()
        waitUntil(90_000) { app.packs.state.value.downloads.values.any { it is Download.Failed } }
        expect(R.string.error_storage)
        tap(R.string.onboarding_later)
        tap(R.string.common_continue)
        // The last step tries again by itself.
        Thread.sleep(5_000)
        expect(R.string.error_storage, 60_000)
        picture("disk-full")
        shell("rm /data/local/tmp/filler")
        tap(R.string.common_try_again)
        expect(R.string.onboarding_try_title, DOWNLOAD_MS)
    }

    @Test
    fun refuses_the_microphone() {
        network("on")
        open()
        tap(R.string.common_continue)
        startDownload()
        tap(R.string.common_continue)
        deny()
        expect(R.string.onboarding_keyboard_title)
        tap(R.string.onboarding_later)
        tap(R.string.common_continue)
        expect(R.string.onboarding_try_title, DOWNLOAD_MS)
        // Whoever changed their mind is asked once more, and then only the settings can allow it.
        tapDescription(R.string.record_start)
        deny()
        expect(R.string.error_microphone_denied)
        picture("microphone-refused")
        tap(R.string.common_open_settings)
        assertTrue(device.wait(Until.hasObject(By.pkg("com.android.settings")), WAIT_MS))
        instrumentation.uiAutomation.grantRuntimePermission(context.packageName, Manifest.permission.RECORD_AUDIO)
        device.pressBack()
        expect(R.string.onboarding_try_title)

        File(context.filesDir, "test.wav").writeBytes(silence())
        tapDescription(R.string.record_start)
        Thread.sleep(3_000)
        tapDescription(R.string.record_finish)
        expect(R.string.error_no_speech)
        picture("silence")
        tap(R.string.onboarding_later)
        waitUntil(WAIT_MS) { app.introduction.step == null }
    }

    @Test
    fun skips_the_languages() {
        open()
        tap(R.string.common_continue)
        tap(R.string.onboarding_later)
        tap(R.string.common_continue)
        allow()
        tap(R.string.onboarding_later)
        tap(R.string.common_continue)
        expect(R.string.onboarding_no_language_title)
        assertEquals(Trial.NoLanguage, Trial.of(app.dictation.state.value, isReady = false, hasLanguage = false))
        picture("no-language")
        tap(R.string.onboarding_no_language_choose)
        expect(R.string.onboarding_languages_title)
        startDownload()
        expect(R.string.onboarding_keyboard_title)
    }

    @Test
    fun turns_the_keyboard_on() {
        open()
        tap(R.string.common_continue)
        tap(R.string.onboarding_later)
        tap(R.string.common_continue)
        allow()
        tap(R.string.common_open_settings)
        assertTrue(device.wait(Until.hasObject(By.pkg("com.android.settings")), WAIT_MS))
        shell("ime enable ${context.packageName}/.ime.LoquaraImeService")
        device.pressBack()
        expect(R.string.anywhere_keyboard)
        Thread.sleep(1_000)
        picture("keyboard-on")
        tap(R.string.common_continue)
        expect(R.string.onboarding_android_tile_title)
    }

    private fun startDownload() {
        val prefix = context.getString(R.string.onboarding_download, "|").substringBefore('|')
        tap(By.textStartsWith(prefix))
    }

    private fun allow() = answer(ALLOW)

    private fun deny() = answer(DENY)

    /** Asks for the microphone, and for notifications after that. */
    private fun answer(button: BySelector) {
        assertNotNull("not asked", device.wait(Until.findObject(button), WAIT_MS))
        while (true) {
            val found = device.wait(Until.findObject(button), 2_000) ?: break
            // The dialog may be closing.
            runCatching { found.click() }
            Thread.sleep(700)
        }
    }

    /** What the first download has already brought, in percent, once it is [least] or more. */
    private fun waitForPercent(least: Int): Int {
        var percent = 0
        waitUntil(120_000) {
            val running = app.packs.state.value.downloads.values.filterIsInstance<Download.Running>().firstOrNull()
            percent = ((running?.fraction ?: 0f) * 100).toInt()
            percent >= least
        }
        return percent
    }

    private fun partial() =
        File(context.filesDir, "packs").walk().filter { it.name.endsWith(".part") }.sumOf { it.length() }

    private fun newest() = app.notes.notes.value.orEmpty().firstOrNull()?.text.orEmpty()

    private fun network(speed: String) {
        shell("setprop debug.loquara.network $speed")
        waitUntil(60_000) { shell("getprop debug.loquara.network.is").trim() == speed }
    }

    private fun speak(asset: String) = instrumentation.context.assets.open(asset).use { input ->
        File(context.filesDir, "test.wav").outputStream().use(input::copyTo)
    }

    /** The recording without its voice. */
    private fun silence() = File(context.filesDir, "test.wav").readBytes().also { it.fill(0, fromIndex = WAV_HEADER) }

    private fun open() = context.startActivity(
        Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    )

    private fun expect(text: Int, timeout: Long = WAIT_MS) {
        val expected = context.getString(text)
        if (device.wait(Until.hasObject(By.text(expected)), timeout) != true) missing(expected)
    }

    private fun tap(text: Int) = tap(By.text(context.getString(text)))

    private fun tapDescription(text: Int) = tap(By.desc(context.getString(text)))

    private fun tap(what: BySelector) {
        repeat(TRIES) {
            try {
                return find(what).click()
            } catch (_: StaleObjectException) {
                // Drawn anew in between.
                Thread.sleep(200)
            }
        }
        missing("$what")
    }

    private fun find(what: BySelector) = device.wait(Until.findObject(what), WAIT_MS) ?: missing("$what")

    private fun missing(what: String): Nothing {
        picture("missing")
        device.dumpWindowHierarchy(File(pictures(), "$look-missing.xml"))
        throw AssertionError("$what is not on the screen: ${app.introduction.step} ${app.packs.state.value}")
    }

    private fun waitUntil(timeout: Long, condition: () -> Boolean) {
        val end = System.currentTimeMillis() + timeout
        while (!condition()) {
            if (System.currentTimeMillis() > end) missing("What the test waited for")
            Thread.sleep(100)
        }
    }

    private fun pictures() = File(context.getExternalFilesDir(null), "pictures").apply { mkdirs() }

    private fun picture(name: String) {
        // A step may still be fading in.
        Thread.sleep(700)
        device.takeScreenshot(File(pictures(), "$look-$name.png"))
    }

    private fun shell(command: String): String =
        ParcelFileDescriptor.AutoCloseInputStream(instrumentation.uiAutomation.executeShellCommand(command))
            .use { it.readBytes().decodeToString() }

    private companion object {
        val ALLOW: BySelector =
            By.res(Pattern.compile(".*:id/permission_allow(_foreground_only)?_button"))
        val DENY: BySelector = By.res(Pattern.compile(".*:id/permission_deny(_and_dont_ask_again)?_button"))
        const val WAIT_MS = 15_000L
        const val DOWNLOAD_MS = 240_000L

        /** As long as the longer recording. */
        const val SPEECH_MS = 8_500L
        const val WAV_HEADER = 44
        const val TRIES = 5
    }
}
