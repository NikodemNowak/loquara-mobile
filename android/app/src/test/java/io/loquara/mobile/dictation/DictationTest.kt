package io.loquara.mobile.dictation

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import io.loquara.mobile.FakeSpeechCore
import io.loquara.mobile.notes.NoteStore
import io.loquara.mobile.settings.SettingsStore
import io.loquara.mobile.speech.LanguagePacks
import io.loquara.mobile.speech.SoundAdvice
import io.loquara.mobile.speech.StreamUpdate
import io.loquara.mobile.speech.Transcript
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
class DictationTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val scope = CoroutineScope(UnconfinedTestDispatcher())
    private val core = FakeSpeechCore()
    private val copied = mutableListOf<String>()
    private val settings by lazy { SettingsStore(folder.root.resolve("settings.json")) }
    private val notes by lazy { NoteStore(ApplicationProvider.getApplicationContext<Context>(), scope, name = null) }
    private val packs by lazy { LanguagePacks(core, settings, scope) }
    private val dictation by lazy { Dictation(core, packs, settings, notes, copied::add, clock = { 5_000 }) }
    private val twoSeconds = FloatArray(2 * Dictation.SAMPLE_RATE)

    @Before
    fun setUp() = packs.add(listOf("pl", "en"))

    @Test
    fun `speech becomes a copied note`() {
        core.transcript = Transcript(" Cześć. ", "pl")
        settings.update { it.withTerm("Łucja") }
        core.updates += StreamUpdate(listOf("Cześć."), "jak", SoundAdvice.TooQuiet)
        val live = dictation.onRecordingStarted(startedAt = 1)
        dictation.onSound(ShortArray(10) { Short.MIN_VALUE })
        assertEquals(1f, dictation.level.value)
        live.hear(ShortArray(10))
        val recording = DictationState(Phase.Recording, 1, listOf("Cześć."), "jak", SoundAdvice.TooQuiet)
        assertEquals(recording, dictation.state.value)
        dictation.onTranscribing()
        // Something still in the stream.
        live.hear(ShortArray(10))
        assertEquals(recording.copy(phase = Phase.Transcribing, advice = null), dictation.state.value)
        dictation.transcribe(twoSeconds)

        val note = notes.notes.value!!.single()
        assertEquals(
            listOf("Cześć.", 5_000L, 2_000L, "pl"),
            listOf(note.text, note.createdAt, note.durationMs, note.language)
        )
        assertEquals(DictationState(lastNote = note), dictation.state.value)
        assertEquals(listOf("Cześć."), copied)
        assertEquals(listOf("pl", "en"), core.heardLanguages)
        assertEquals(listOf("Łucja"), core.heardVocabulary)
    }

    private fun dictate(whileSpeaking: () -> Unit = {}) {
        val live = dictation.onRecordingStarted(startedAt = 1)
        live.hear(ShortArray(10))
        whileSpeaking()
        live.hear(ShortArray(10))
        dictation.onTranscribing()
        dictation.finish(live, 2_000) { twoSeconds }
        assertEquals(2_000L, dictation.state.value.lastNote?.durationMs)
        waitUntil { core.openStreams == 0 }
    }

    private fun waitUntil(condition: () -> Boolean) {
        val end = System.nanoTime() + 5_000_000_000
        while (!condition() && System.nanoTime() < end) Thread.sleep(5)
        assertTrue(condition())
    }

    @Test
    fun `words in one language are not recognized twice`() {
        core.transcript = Transcript("Hi.", "en")
        settings.update { it.copy(language = "en") }
        dictate()
        assertEquals(1 to 0, core.finishedStreams to core.transcribed)
    }

    @Test
    fun `the whole recording decides among several languages`() {
        core.transcript = Transcript("Hi.", "en")
        dictate()
        assertEquals(0 to 1, core.finishedStreams to core.transcribed)
        // Chosen only when the words were already there.
        dictate { settings.update { it.copy(language = "en") } }
        assertEquals(0 to 2, core.finishedStreams to core.transcribed)
    }

    @Test
    fun `the recording is recognized when the words broke off`() {
        core.transcript = Transcript("Hi.", "en")
        settings.update { it.copy(language = "en") }
        val live = dictation.onRecordingStarted(startedAt = 1)
        live.hear(ShortArray(10))
        core.recognitionFails = true
        live.hear(ShortArray(10))
        core.recognitionFails = false
        dictation.finish(live, 2_000) { twoSeconds }
        assertEquals("Hi.", dictation.state.value.lastNote?.text)
        assertEquals(0 to 1, core.finishedStreams to core.transcribed)
    }

    @Test
    fun `copying can be turned off`() {
        settings.update { it.copy(copyNotes = false) }
        core.transcript = Transcript("Hi.", "en")
        dictation.transcribe(twoSeconds)
        assertEquals(emptyList<String>(), copied)
    }

    @Test
    fun `silence and failures are explained and make no note`() {
        dictation.transcribe(twoSeconds)
        assertEquals(DictationState(error = DictationError.NoSpeech), dictation.state.value)

        core.recognitionFails = true
        dictation.transcribe(twoSeconds)
        assertEquals(DictationError.RecognitionFailed, dictation.state.value.error)

        listOf("pl", "en").forEach(packs::remove)
        dictation.transcribe(twoSeconds)
        assertEquals(DictationError.NoLanguage, dictation.state.value.error)
        assertEquals(emptyList<Any>(), notes.notes.value)
    }
}
