package io.loquara.mobile.ime

import android.Manifest
import android.content.ClipDescription
import android.content.ClipboardManager
import android.inputmethodservice.InputMethodService
import android.os.Looper
import android.text.InputType
import android.view.View
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import androidx.test.core.app.ApplicationProvider
import io.loquara.mobile.dictation.DictationService
import io.loquara.mobile.dictation.OfferSurface
import io.loquara.mobile.dictation.Phase
import io.loquara.mobile.speech.Transcript
import io.loquara.mobile.ui.TestApp
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.util.ReflectionHelpers

@RunWith(RobolectricTestRunner::class)
@Config(application = TestApp::class)
class LoquaraImeServiceTest {
    private val app = ApplicationProvider.getApplicationContext<TestApp>()
    private val main = shadowOf(Looper.getMainLooper())
    private val recording = Robolectric.buildService(DictationService::class.java)
    private val keyboard = Robolectric.buildService(LoquaraImeService::class.java)

    @Suppress("DEPRECATION")
    private val method by lazy {
        keyboard.get().onCreateInputMethodInterface() as InputMethodService.InputMethodImpl
    }
    private val state get() = app.dictation.state.value

    /** A text field of another app. */
    private inner class Field(
        id: Int,
        type: Int = InputType.TYPE_CLASS_TEXT,
        app: String = "com.example.chat"
    ) : BaseInputConnection(View(this@LoquaraImeServiceTest.app), true) {
        val info = EditorInfo().apply {
            packageName = app
            fieldId = id
            inputType = type
        }
        val text get() = editable.toString()
    }

    @Before
    fun setUp() {
        // Stands in for the microphone.
        app.filesDir.resolve("test.wav").writeBytes(ByteArray(44))
        shadowOf(app).grantPermissions(Manifest.permission.RECORD_AUDIO)
        app.packs.add(listOf("en"))
        waitUntil { app.packs.usableLanguages().isNotEmpty() && app.notes.notes.value != null }
        app.fakeCore.transcript = Transcript("Hello.", "en")
        recording.create()
        keyboard.create()
    }

    @After
    fun tearDown() {
        keyboard.destroy()
        recording.destroy()
        app.notes.close()
    }

    private fun waitUntil(condition: () -> Boolean) {
        val end = System.nanoTime() + 5_000_000_000
        while (!condition()) {
            assertTrue("Timed out: $state", System.nanoTime() < end)
            Thread.sleep(5)
            settle()
        }
    }

    /** Passes what the keyboard asks for to the service. */
    private fun settle() {
        main.idle()
        while (true) recording.get().onStartCommand(shadowOf(app).nextStartedService ?: return, 0, 1)
    }

    /** The window itself needs more of Android than there is in a test. */
    private fun show() {
        ReflectionHelpers.setField(InputMethodService::class.java, keyboard.get(), "mDecorViewVisible", true)
        keyboard.get().onStartInputView(keyboard.get().currentInputEditorInfo, false)
    }

    private fun hide() {
        keyboard.get().onFinishInputView(false)
        ReflectionHelpers.setField(InputMethodService::class.java, keyboard.get(), "mDecorViewVisible", false)
    }

    /** The user taps the field, and the keyboard comes. */
    private fun enter(field: Field) {
        method.startInput(field, field.info)
        show()
        settle()
    }

    private fun tapMicrophone() {
        keyboard.get().dictate()
        settle()
    }

    private fun waitForNote(count: Int = 1) = waitUntil {
        state.phase == Phase.Idle && app.notes.notes.value?.size == count
    }

    @Test
    fun `text comes into the field it was dictated for`() {
        val field = Field(1)
        enter(field)
        tapMicrophone()
        assertEquals(Phase.Recording, state.phase)
        tapMicrophone()
        waitUntil { field.text.isNotEmpty() }
        assertEquals("Hello.", field.text)
    }

    @Test
    fun `text does not come into another conversation of the same app`() {
        enter(Field(1))
        tapMicrophone()
        hide()
        DictationService.finish(app)
        settle()
        waitForNote()
        // Both conversations have the same kind of field.
        val other = Field(1)
        enter(other)
        assertEquals("", other.text)
        // The user can still have it there, once.
        assertTrue(app.dictation.pending.isWaiting.value)
        keyboard.get().paste("Hello.")
        assertFalse(app.dictation.pending.isWaiting.value)
        keyboard.get().onStartInputView(other.info, true)
        assertEquals("Hello.", other.text)
    }

    @Test
    fun `text does not come into another field of the same page`() {
        val page = Field(1)
        enter(page)
        tapMicrophone()
        DictationService.finish(app)
        // Android tells about fields of a page as if one field changed.
        page.info.hintText = "Reply"
        method.restartInput(page, page.info)
        waitForNote()
        settle()
        assertEquals("", page.text)
    }

    @Test
    fun `text comes into the field in which the user finished`() {
        enter(Field(1))
        tapMicrophone()
        hide()
        val other = Field(2, app = "com.example.mail")
        enter(other)
        tapMicrophone()
        waitUntil { other.text.isNotEmpty() }
        assertEquals("Hello.", other.text)
    }

    @Test
    fun `text waits for the keyboard to come back to its field`() {
        val field = Field(1)
        enter(field)
        tapMicrophone()
        hide()
        DictationService.finish(app)
        settle()
        waitForNote()
        assertEquals("", field.text)
        show()
        settle()
        assertEquals("Hello.", field.text)
    }

    @Test
    fun `nothing is recorded in a password field`() {
        val types = listOf(
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD,
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD,
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD,
            InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_VARIATION_PASSWORD
        )
        for (type in types) {
            enter(Field(1, type))
            tapMicrophone()
            assertEquals(Phase.Idle, state.phase)
        }
    }

    @Test
    fun `text that came into its field is not copied`() {
        val field = Field(1)
        enter(field)
        tapMicrophone()
        tapMicrophone()
        waitUntil { field.text.isNotEmpty() }
        assertEquals("Hello.", field.text)
        settle()
        assertFalse(state.isCopied)
        assertEquals(null, app.getSystemService(ClipboardManager::class.java).primaryClip)
    }

    @Test
    fun `text with nowhere to go is copied, but not shown or kept by others`() {
        DictationService.start(app)
        settle()
        DictationService.finish(app)
        settle()
        waitForNote()
        val clip = app.getSystemService(ClipboardManager::class.java).primaryClip!!
        assertEquals("Hello.", clip.getItemAt(0).text)
        assertTrue(clip.description.extras.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE))
    }

    @Test
    fun `hiding the keyboard dismisses an open keyboard offer`() {
        app.settings.update { it.copy(onboarded = true) }
        val take = app.dictation.onRecordingStarted(startedAt = 1, surface = OfferSurface.Keyboard)
        take.recording.append(ShortArray(4 * 16_000) { 1_000 })
        app.dictation.onTranscribing()
        app.fakeCore.foreignLanguage = "de"
        val check = app.dictation.transcribe(take)!!
        assertTrue(app.dictation.checkForeign(check))
        assertEquals(OfferSurface.Keyboard, state.offer!!.surface)

        hide()
        assertEquals(null, state.offer)
    }
}
