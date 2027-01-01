package io.loquara.mobile.dictation

import android.app.Notification
import android.app.NotificationManager
import android.content.Intent
import android.media.AudioRecord
import android.os.Looper
import android.view.accessibility.AccessibilityManager
import androidx.test.core.app.ApplicationProvider
import io.loquara.mobile.R
import io.loquara.mobile.speech.Transcript
import io.loquara.mobile.ui.NoteActions
import io.loquara.mobile.ui.TestApp
import java.time.Duration
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAudioRecord

@RunWith(RobolectricTestRunner::class)
@Config(application = TestApp::class)
class DiscardingTest {
    private val app = ApplicationProvider.getApplicationContext<TestApp>()
    private val main = shadowOf(Looper.getMainLooper())
    private val service = Robolectric.buildService(DictationService::class.java)
    private val state get() = app.dictation.state.value
    private val notes get() = app.notes.notes.value.orEmpty().map { it.text }
    private val isRunning get() = !shadowOf(service.get()).isStoppedBySelf
    private val notification: Notification?
        get() = shadowOf(app.getSystemService(NotificationManager::class.java)).allNotifications.lastOrNull()
    private val buttons get() = notification?.actions.orEmpty().map { it.title.toString() }

    @Before
    fun setUp() {
        // Stands in for the microphone.
        app.filesDir.resolve("test.wav").writeBytes(ByteArray(44))
        app.packs.add(listOf("en"))
        waitUntil { app.packs.usableLanguages().isNotEmpty() && app.notes.notes.value != null }
        app.fakeCore.transcript = Transcript("Hello.", "en")
        service.create()
    }

    @After
    fun tearDown() {
        service.destroy()
        app.notes.close()
    }

    private fun send(action: String) {
        service.get().onStartCommand(Intent("io.loquara.mobile.$action"), 0, 1)
    }

    private fun waitUntil(condition: () -> Boolean) {
        val end = System.nanoTime() + 5_000_000_000
        while (!condition()) {
            assertTrue("Timed out: $state", System.nanoTime() < end)
            Thread.sleep(5)
            main.idle()
        }
    }

    private fun pass(millis: Long) = main.idleFor(Duration.ofMillis(millis))

    private fun dictate(millis: Long) {
        send("START")
        assertEquals(Phase.Recording, state.phase)
        pass(millis)
    }

    @Test
    fun `only a recording of five seconds or more can be brought back`() {
        assertFalse(Discarding.canRestore(0))
        assertFalse(Discarding.canRestore(4_999))
        assertTrue(Discarding.canRestore(5_000))
    }

    @Test
    fun `there is more time with a screen reader`() {
        assertEquals(8_000L, Discarding.timeToRestore(app))
        val accessibility = shadowOf(app.getSystemService(AccessibilityManager::class.java))
        accessibility.setTouchExplorationEnabled(true)
        assertEquals(20_000L, Discarding.timeToRestore(app))
    }

    @Test
    fun `a slip disappears at once`() {
        dictate(4_900)
        send("DISCARD")
        assertEquals(DictationState(), state)
        assertFalse(isRunning)
        send("RESTORE")
        assertEquals(DictationState(), state)
    }

    @Test
    fun `a long dictation can be restored like a finished one`() {
        dictate(5_000)
        app.dictation.pending.expect(CHAT)
        send("DISCARD")
        assertEquals(DictationState(canRestore = true), state)
        assertTrue(isRunning)
        assertEquals(listOf(app.getString(R.string.record_restore)), buttons)
        pass(7_900)
        send("RESTORE")
        assertEquals(Phase.Transcribing, state.phase)
        assertFalse(state.canRestore)
        send("RESTORE")
        waitUntil { state.phase == Phase.Idle }
        assertEquals("Hello.", state.lastNote?.text)
        assertEquals(listOf("Hello."), notes)
        val inserted = mutableListOf<String>()
        repeat(2) { app.dictation.pending.deliver(CHAT, System.currentTimeMillis(), inserted::add) }
        assertEquals(listOf("Hello."), inserted)
        waitUntil { !isRunning }
        pass(10_000)
        assertEquals("Hello.", state.lastNote?.text)
    }

    @Test
    fun `nobody restores it, so it is gone`() {
        dictate(6_000)
        send("DISCARD")
        pass(8_000)
        assertEquals(DictationState(), state)
        assertFalse(isRunning)
        send("RESTORE")
        assertEquals(DictationState(), state)
        assertEquals(emptyList<String>(), notes)
        waitUntil { app.filesDir.resolve("recordings").list().isNullOrEmpty() }
    }

    @Test
    fun `the next dictation replaces it`() {
        dictate(6_000)
        send("DISCARD")
        dictate(3_000)
        assertFalse(state.canRestore)
        send("RESTORE")
        assertEquals(Phase.Recording, state.phase)
        pass(6_000)
        assertEquals("the end of the first one does not concern it", Phase.Recording, state.phase)
        send("FINISH")
        waitUntil { state.phase == Phase.Idle }
        assertEquals(listOf("Hello."), notes)
    }

    @Test
    @Suppress("DEPRECATION")
    fun `a microphone that breaks just before the end costs nothing`() {
        app.filesDir.resolve("test.wav").delete()
        ShadowAudioRecord.setSource(object : ShadowAudioRecord.AudioRecordSource {
            override fun readInShortArray(data: ShortArray, offset: Int, size: Int, isBlocking: Boolean) =
                AudioRecord.ERROR_DEAD_OBJECT
        })
        send("START")
        assertEquals(Phase.Recording, state.phase)
        val end = System.nanoTime() + 5_000_000_000
        while (main.isIdle && System.nanoTime() < end) Thread.sleep(5)
        // The user is quicker than the bad news, which waits for the main thread.
        send("FINISH")
        main.idle()
        assertNull(state.error)
        waitUntil { state.phase == Phase.Idle }
        assertEquals("Hello.", state.lastNote?.text)
    }

    @Test
    fun `deleting all notes includes what was thrown away`() {
        dictate(6_000)
        send("DISCARD")
        NoteActions(app, app).deleteAll()
        // Robolectric only records what is sent to a service.
        val sent = shadowOf(app).nextStartedService
        assertEquals(DictationService::class.java.name, sent.component?.className)
        service.get().onStartCommand(sent, 0, 1)
        assertEquals(DictationState(), state)
        assertFalse(isRunning)
    }

    @Test
    fun `a slip does not end the time to restore`() {
        dictate(6_000)
        send("DISCARD")
        pass(7_000)
        dictate(2_000)
        assertFalse(state.canRestore)
        send("DISCARD")
        assertEquals(DictationState(canRestore = true), state)
        assertEquals(listOf(app.getString(R.string.record_restore)), buttons)
        pass(7_900)
        assertTrue(isRunning)
        send("RESTORE")
        waitUntil { state.phase == Phase.Idle }
        assertEquals(listOf("Hello."), notes)
    }

    @Test
    fun `a slip that becomes a note does not end the time to restore`() {
        dictate(6_000)
        send("DISCARD")
        dictate(2_000)
        send("FINISH")
        waitUntil { state.canRestore }
        assertEquals("Hello.", state.lastNote?.text)
        send("RESTORE")
        waitUntil { state.phase == Phase.Idle }
        assertEquals(listOf("Hello.", "Hello."), notes)
        waitUntil { !isRunning }
    }

    @Test
    fun `the last word is still heard after the tap`() {
        dictate(1_000)
        waitUntil { app.fakeCore.heardSamples > 0 }
        val before = app.fakeCore.heardSamples
        send("FINISH")
        assertEquals(Phase.Transcribing, state.phase)
        waitUntil { state.phase == Phase.Idle }
        val after = app.fakeCore.heardSamples - before
        // The stand-in for the microphone may run a little slow.
        assertTrue("$after samples", after >= Dictation.SAMPLE_RATE * 150 / 1000)
    }

    @Test
    fun `a discarded recording does not come back when the app ends`() {
        dictate(6_000)
        send("DISCARD")
        val folder = app.filesDir.resolve("recordings")
        waitUntil { folder.list().orEmpty().any { it.endsWith(".discarded") } }
        // What the next start of the app sees.
        val later = RecordingFolder(folder)
        assertEquals(null, later.takeLeftover(0) { true })
        assertEquals(emptyList<String>(), folder.list()?.toList())
    }

    @Test
    fun `a recording is kept when Android ends the service`() {
        dictate(6_000)
        waitUntil { app.filesDir.resolve("recordings").listFiles().orEmpty().any { it.length() > 0 } }
        service.destroy()
        assertEquals(DictationState(), state)
        waitUntil {
            app.dictation.rescue()
            notes.isNotEmpty()
        }
        assertEquals(listOf("Hello."), notes)
        assertTrue(state.hasRescued)
        assertEquals(emptyList<String>(), app.filesDir.resolve("recordings").list()?.toList())
        service.create()
    }

    @Test
    fun `nothing is left when Android ends the service`() {
        dictate(6_000)
        send("DISCARD")
        service.destroy()
        assertEquals(DictationState(), state)
        service.create()
    }

    private companion object {
        const val CHAT = "com.example.chat"
    }
}
