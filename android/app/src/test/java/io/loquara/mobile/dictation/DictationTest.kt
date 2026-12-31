package io.loquara.mobile.dictation

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import io.loquara.mobile.FakeSpeechCore
import io.loquara.mobile.notes.NoteStore
import io.loquara.mobile.settings.SettingsStore
import io.loquara.mobile.speech.LanguagePacks
import io.loquara.mobile.speech.Part
import io.loquara.mobile.speech.SoundAdvice
import io.loquara.mobile.speech.StreamUpdate
import io.loquara.mobile.speech.Transcript
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import org.junit.Assert.assertEquals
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
    private var now = 5_000L
    private val copied = mutableListOf<String>()
    private val settings by lazy { SettingsStore(folder.root.resolve("settings.json")) }
    private val notes by lazy { NoteStore(ApplicationProvider.getApplicationContext<Context>(), scope, name = null) }
    private val packs by lazy { LanguagePacks(core, settings, scope) }
    private val recordings by lazy { folder.root.resolve("recordings") }
    private val dictation by lazy { start() }

    @Before
    fun setUp() = packs.add(listOf("pl", "en"))

    /** The app as it is after a start. */
    private fun start() =
        Dictation(core, packs, settings, notes, RecordingFolder(recordings), copied::add, clock = { now })

    /** Two seconds of sound. */
    private fun record(dictation: Dictation = this.dictation) =
        dictation.onRecordingStarted(startedAt = 1).also { it.recording.append(ShortArray(2 * Dictation.SAMPLE_RATE)) }

    @Test
    fun `speech becomes a copied note`() {
        core.transcript = Transcript(" Cześć. ", "pl")
        settings.update { it.withTerm("Łucja") }
        core.updates += StreamUpdate(listOf("Cześć."), "jak", SoundAdvice.TooQuiet)
        val take = record()
        dictation.onSound(ShortArray(10) { Short.MIN_VALUE })
        assertEquals(1f, dictation.level.value)
        take.hear()
        val recording = DictationState(Phase.Recording, 1, listOf("Cześć."), "jak", SoundAdvice.TooQuiet)
        assertEquals(recording, dictation.state.value)
        dictation.onTranscribing()
        // Something still in the stream.
        take.hear()
        assertEquals(recording.copy(phase = Phase.Transcribing, advice = null), dictation.state.value)
        dictation.transcribe(take)

        val note = notes.notes.value!!.single()
        assertEquals(
            listOf("Cześć.", 5_000L, 2_000L, "pl"),
            listOf(note.text, note.createdAt, note.durationMs, note.language)
        )
        assertEquals(DictationState(lastNote = note), dictation.state.value)
        assertEquals(listOf("Cześć."), copied)
        assertEquals(listOf("pl", "en"), core.heardLanguages)
        assertEquals(listOf("Łucja"), core.heardVocabulary)
        assertEquals(0, core.openStreams)
        assertEquals(emptyList<String>(), files())
    }

    private fun files() = recordings.list().orEmpty().toList()

    @Test
    fun `copying can be turned off`() {
        settings.update { it.copy(copyNotes = false) }
        core.transcript = Transcript("Hi.", "en")
        dictation.transcribe(record(), Ending.LimitReached)
        assertEquals(emptyList<String>(), copied)
        assertEquals(Ending.LimitReached, dictation.state.value.ending)
        dictation.dismiss()
        assertEquals(null, dictation.state.value.ending)
    }

    @Test
    fun `silence and failures are explained and make no note`() {
        dictation.transcribe(record())
        assertEquals(DictationState(error = DictationError.NoSpeech), dictation.state.value)
        assertEquals(emptyList<String>(), files())

        core.recognitionFails = true
        dictation.transcribe(record())
        assertEquals(DictationError.RecognitionFailed, dictation.state.value.error)

        listOf("pl", "en").forEach(packs::remove)
        dictation.transcribe(record())
        assertEquals(DictationError.NoLanguage, dictation.state.value.error)
        assertEquals(emptyList<Any>(), notes.notes.value)
    }

    @Test
    fun `a recording that failed is tried again`() {
        core.recognitionFails = true
        dictation.transcribe(record())
        core.recognitionFails = false
        core.transcript = Transcript("Hi.", "en")
        dictation.rescue()
        assertEquals("not at once", emptyList<Any>(), notes.notes.value)
        now += 60_001
        dictation.rescue()
        assertEquals("Hi.", notes.notes.value!!.single().text)
        assertEquals(emptyList<String>(), files())
        assertEquals(emptyList<String>(), copied)
    }

    @Test
    fun `what a crash cut off is finished after the last part`() {
        core.updates += StreamUpdate(listOf("One."), "", null, parts = listOf(Part("One.", "en", 20_000)))
        val take = record()
        take.hear()
        // The app is gone. It starts again, somewhat later.
        take.recording.close()
        now += 100_000
        core.transcript = Transcript("Two.", "en")
        core.heardSamples = 0
        val next = start()
        next.rescue()
        val note = notes.notes.value!!.single()
        assertEquals(
            listOf("One.\n\nTwo.", 7_000L, 2_000L, "en"),
            listOf(note.text, note.createdAt, note.durationMs, note.language)
        )
        assertEquals(12_000, core.heardSamples)
        assertEquals("goes on in the same language", listOf("en"), core.heardLanguages)
        assertEquals(DictationState(hasRescued = true), next.state.value)
        assertEquals(emptyList<String>(), files())
    }

    @Test
    fun `nothing comes back after everything was deleted`() {
        core.transcript = Transcript("Too late.", "en")
        core.duringRecognition = dictation::deleteAll
        val finished = record()
        dictation.onTranscribing()
        dictation.transcribe(finished)
        assertEquals(DictationState(), dictation.state.value)

        record().recording.close()
        dictation.onInterrupted()
        dictation.rescue()
        core.duringRecognition = {
            dictation.deleteAll()
            core.recognitionFails = true
        }
        record().recording.close()
        dictation.onInterrupted()
        dictation.rescue()
        assertEquals(emptyList<Any>(), notes.notes.value)
        assertEquals(emptyList<String>(), copied)
        assertEquals(emptyList<String>(), files())
    }

    @Test
    fun `a dictation that still runs survives deleting the others`() {
        core.transcript = Transcript("Hi.", "en")
        val take = record()
        dictation.deleteAll()
        dictation.onTranscribing()
        dictation.transcribe(take)
        assertEquals("Hi.", notes.notes.value!!.single().text)
    }

    @Test
    fun `a new dictation comes first`() {
        core.transcript = Transcript("Old.", "en")
        record().recording.close()
        val next = start()
        val new = record(next)
        next.rescue()
        assertEquals(emptyList<Any>(), notes.notes.value)
        assertEquals(Phase.Recording, next.state.value.phase)
        core.transcript = Transcript("New.", "en")
        next.onTranscribing()
        now += 50_000
        next.transcribe(new)
        core.transcript = Transcript("Old.", "en")
        next.rescue()
        assertEquals("the newest is on top", listOf("New.", "Old."), notes.notes.value!!.map { it.text })
    }
}
