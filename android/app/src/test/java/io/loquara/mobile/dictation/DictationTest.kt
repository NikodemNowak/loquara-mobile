package io.loquara.mobile.dictation

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import androidx.test.core.app.ApplicationProvider
import io.loquara.mobile.FakeSpeechCore
import io.loquara.mobile.notes.NoteStore
import io.loquara.mobile.settings.SettingsStore
import io.loquara.mobile.speech.DownloadFailure
import io.loquara.mobile.speech.LanguagePacks
import io.loquara.mobile.speech.Part
import io.loquara.mobile.speech.SoundAdvice
import io.loquara.mobile.speech.StreamUpdate
import io.loquara.mobile.speech.Transcript
import java.util.Locale
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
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
    private fun start(locale: Locale = Locale.ENGLISH) = Dictation(
        core,
        packs,
        settings,
        notes,
        RecordingFolder(recordings),
        copied::add,
        background = scope,
        clock = { now },
        locale = { locale }
    )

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
        assertEquals(DictationState(lastNote = note, isCopied = true), dictation.state.value)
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
    fun `text for a field is copied only when it did not get there`() {
        core.transcript = Transcript("Hi.", "en")
        dictation.pending.expect("field")
        dictation.transcribe(record())
        dictation.pending.deliver("field", 5_000) { true }
        dictation.onFieldTried()
        assertEquals(emptyList<String>(), copied)
        assertFalse(dictation.state.value.isCopied)

        dictation.pending.expect("field")
        dictation.transcribe(record())
        assertEquals(emptyList<String>(), copied)
        repeat(2) { dictation.onFieldTried() }
        assertEquals(listOf("Hi."), copied)
        assertTrue(dictation.state.value.isCopied)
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
    fun `a long recording without a word is kept until its language is added`() {
        fun speakFor(seconds: Int) = dictation.onRecordingStarted(startedAt = 1).also {
            repeat(seconds) { _ -> it.recording.append(ShortArray(Dictation.SAMPLE_RATE) { 1_000 }) }
        }
        dictation.transcribe(speakFor(4))
        assertEquals(DictationError.NoSpeech, dictation.state.value.error)
        assertEquals("a slip", emptyList<String>(), files())

        dictation.transcribe(speakFor(5))
        assertEquals(DictationError.NothingRecognized, dictation.state.value.error)
        val spokenAt = now
        now += 2 * DAY
        core.transcript = Transcript("Ahoj.", "cs")
        start().rescue()
        assertEquals("the same languages again help nobody", emptyList<Any>(), notes.notes.value)
        packs.add(listOf("cs"))
        start().rescue()
        val note = notes.notes.value!!.single()
        assertEquals(listOf("Ahoj.", spokenAt + 5_000, 5_000L), listOf(note.text, note.createdAt, note.durationMs))
        assertEquals(emptyList<String>(), files())
    }

    @Test
    fun `a recording that nobody added a language for is deleted after a month`() {
        val take = dictation.onRecordingStarted(startedAt = 1)
        take.recording.append(ShortArray(6 * Dictation.SAMPLE_RATE))
        take.recording.close()
        dictation.onInterrupted()
        now += 60_000
        dictation.rescue()
        assertEquals(
            "cut off, and nothing was recognized",
            DictationError.NothingRecognized,
            dictation.state.value.error
        )
        now += 30 * DAY
        dictation.rescue()
        assertEquals(2, files().size)
        now += 1
        dictation.rescue()
        assertEquals(emptyList<String>(), files())
    }

    @Test
    fun `a note that cannot be saved closes nothing and loses nothing`() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val store = NoteStore(context, scope, name = "full.db")
        assertEquals(emptyList<Any>(), store.notes.value)
        val disk = SQLiteDatabase.openDatabase(
            context.getDatabasePath("full.db").path,
            null,
            SQLiteDatabase.OPEN_READWRITE
        )
        disk.execSQL("CREATE TRIGGER full BEFORE INSERT ON notes BEGIN SELECT RAISE(FAIL, 'disk is full'); END")
        val dictation =
            Dictation(core, packs, settings, store, RecordingFolder(recordings), copied::add, clock = { now })
        core.transcript = Transcript("Hi.", "en")
        dictation.transcribe(record(dictation))
        assertEquals(DictationError.NotSaved, dictation.state.value.error)
        assertEquals(listOf("Hi."), copied)
        dictation.dismiss()
        now += 61_000
        dictation.rescue()
        assertEquals(DictationError.NotSaved, dictation.state.value.error)
        assertEquals(emptyList<Any>(), store.notes.value)

        disk.execSQL("DROP TRIGGER full")
        disk.close()
        now += DAY + 1
        dictation.rescue()
        assertEquals("Hi.", store.notes.value!!.single().text)
        assertEquals(emptyList<String>(), files())
        store.close()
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

    @Test
    fun `offers a foreign language without delaying the note`() {
        settings.update { it.copy(onboarded = true) }
        core.transcript = Transcript("Wrong words.", "en")
        core.foreignLanguage = "de"
        val take = recordWithSeconds(4)
        val check = dictation.transcribe(take)!!
        // Note is already saved and copied before the foreign-language check runs.
        assertEquals("Wrong words.", notes.notes.value!!.single().text)
        assertEquals(listOf("Wrong words."), copied)
        assertNull(dictation.state.value.offer)

        assertTrue(dictation.checkForeign(check))
        assertEquals(listOf("pl", "en"), core.checkedForeignLanguages)
        assertEquals(4 * Dictation.SAMPLE_RATE, core.checkedForeignSamples)
        val offer = dictation.state.value.offer!!
        assertEquals("de", offer.code)
        assertEquals("German", offer.languageName)
        assertEquals(32_000_000L, offer.downloadBytes)
        assertEquals(OfferStep.Asking, offer.step)
        assertEquals(OfferSurface.App, offer.surface)
        // Recording stays kept while the question is open.
        assertTrue(files().any { it.endsWith(".pcm") })
        assertTrue(files().any { it.endsWith(".offer") })
    }

    @Test
    fun `polish language name in an offer starts with a lowercase letter`() {
        settings.update { it.copy(onboarded = true) }
        val polish = start(Locale.forLanguageTag("pl-PL"))
        core.transcript = Transcript("Złe słowa.", "pl")
        core.foreignLanguage = "de"
        val check = polish.transcribe(recordWithSeconds(4, polish))!!
        assertTrue(polish.checkForeign(check))
        assertEquals("niemiecki", polish.state.value.offer!!.languageName)
    }

    @Test
    fun `checks at most the first sixty seconds of audio`() {
        settings.update { it.copy(onboarded = true) }
        core.transcript = Transcript("Long.", "en")
        core.foreignLanguage = "de"
        val check = dictation.transcribe(recordWithSeconds(75))!!
        assertTrue(dictation.checkForeign(check))
        assertEquals(Dictation.MAX_FOREIGN_SAMPLES, core.checkedForeignSamples)
    }

    @Test
    fun `never asks during onboarding or for chosen languages or when unavailable`() {
        core.transcript = Transcript("Hi.", "en")
        core.foreignLanguage = "de"
        // Not onboarded yet.
        assertNull(dictation.transcribe(recordWithSeconds(4)))
        assertEquals(emptyList<String>(), files())

        settings.update { it.copy(onboarded = true) }
        // Already chosen.
        core.foreignLanguage = "en"
        val chosenCheck = dictation.transcribe(recordWithSeconds(4))!!
        assertFalse(dictation.checkForeign(chosenCheck))
        assertNull(dictation.state.value.offer)
        assertEquals(emptyList<String>(), files())

        // Core throws because LID files are missing.
        core.foreignLanguage = null
        core.foreignLanguageFailure = "missing tinylid"
        val failedCheck = dictation.transcribe(recordWithSeconds(4))!!
        assertFalse(dictation.checkForeign(failedCheck))
        assertNull(dictation.state.value.offer)
        assertNull(dictation.state.value.error)
        assertEquals(emptyList<String>(), files())
    }

    @Test
    fun `offer replaces nothing recognized error and creates a note when accepted`() {
        settings.update { it.copy(onboarded = true) }
        core.transcript = Transcript("", "")
        core.foreignLanguage = "de"
        val check = dictation.transcribe(recordWithSeconds(6))!!
        assertEquals(DictationError.NothingRecognized, dictation.state.value.error)
        assertTrue(dictation.checkForeign(check))
        assertNull(dictation.state.value.error)
        assertNotNull(dictation.state.value.offer)

        core.transcript = Transcript("Hallo Welt.", "de")
        dictation.acceptOffer()
        dictation.onPacksChanged(packs.state.value)
        val note = notes.notes.value!!.single()
        assertEquals("Hallo Welt.", note.text)
        assertEquals("de", note.language)
        assertEquals("Hallo Welt.", (dictation.state.value.offer!!.step as OfferStep.Done).text)
        dictation.undoOffer()
        assertEquals("a note that was never there goes", emptyList<Any>(), notes.notes.value)
        assertEquals(emptyList<String>(), copied)
        assertEquals(emptyList<String>(), files())
    }

    @Test
    fun `declining an offer deletes the recording and suppresses that language until restart`() {
        settings.update { it.copy(onboarded = true) }
        core.transcript = Transcript("Wrong.", "en")
        core.foreignLanguage = "de"
        val first = dictation.transcribe(recordWithSeconds(4))!!
        assertTrue(dictation.checkForeign(first))
        dictation.declineOffer()
        assertNull(dictation.state.value.offer)
        assertEquals(emptyList<String>(), files())

        val second = dictation.transcribe(recordWithSeconds(4))!!
        assertFalse(dictation.checkForeign(second))
        assertNull(dictation.state.value.offer)
        assertEquals(emptyList<String>(), files())

        val restarted = start()
        val third = restarted.transcribe(recordWithSeconds(4, restarted))!!
        assertTrue(restarted.checkForeign(third))
        assertNotNull(restarted.state.value.offer)
    }

    @Test
    fun `accepting an already installed pack skips download and updates the note without auto copying`() {
        settings.update { it.copy(onboarded = true) }
        core.transcript = Transcript("Old text.", "pl")
        core.foreignLanguage = "cs"
        val check = dictation.transcribe(recordWithSeconds(4))!!
        assertTrue(dictation.checkForeign(check))
        val offer = dictation.state.value.offer!!
        assertEquals(0L, offer.downloadBytes)
        copied.clear()
        dictation.pending.expect("field")

        core.transcript = Transcript("Nový text.", "cs")
        dictation.acceptOffer()
        assertEquals("cs", core.heardLanguages!!.first())
        val updated = notes.notes.value!!.single()
        assertEquals("Nový text.", updated.text)
        assertEquals("cs", updated.language)
        val done = dictation.state.value.offer!!.step as OfferStep.Done
        assertEquals("Old text.", done.original)
        assertEquals("Old text.", done.previous!!.text)
        assertEquals(emptyList<String>(), copied)
        assertFalse(dictation.pending.isWaiting.value)
        assertEquals(emptyList<String>(), files())

        dictation.copyOffer()
        assertEquals(listOf("Nový text."), copied)
        assertNotNull("stays until it is closed", dictation.state.value.offer)

        dictation.undoOffer()
        assertEquals("Old text.", notes.notes.value!!.single().text)
        assertEquals("pl", notes.notes.value!!.single().language)
        assertNull(dictation.state.value.offer)
    }

    @Test
    fun `failed download stays retryable and cancelling deletes the recording`() {
        settings.update { it.copy(onboarded = true) }
        core.transcript = Transcript("Old.", "en")
        core.foreignLanguage = "de"
        core.downloadFailure = DownloadFailure.Network
        val check = dictation.transcribe(recordWithSeconds(4))!!
        assertTrue(dictation.checkForeign(check))
        dictation.acceptOffer()
        dictation.onPacksChanged(packs.state.value)
        val failed = dictation.state.value.offer!!.step as OfferStep.Downloading
        assertEquals(DownloadFailure.Network, failed.failure)

        core.downloadFailure = null
        core.transcript = Transcript("Guten Tag.", "de")
        dictation.retryOffer()
        dictation.onPacksChanged(packs.state.value)
        assertEquals("Guten Tag.", notes.notes.value!!.single().text)
        assertEquals("de", notes.notes.value!!.single().language)
        assertEquals(emptyList<String>(), files())

        // Decline during a running/failed download cancels and removes the added language (separate pack "zh").
        core.foreignLanguage = "zh-Hans"
        settings.update { it.withoutLanguage("zh-Hans") }
        core.downloadFailure = DownloadFailure.Network
        val second = dictation.transcribe(recordWithSeconds(4))!!
        assertTrue(dictation.checkForeign(second))
        dictation.acceptOffer()
        dictation.onPacksChanged(packs.state.value)
        dictation.declineOffer()
        assertFalse("zh-Hans" in settings.settings.value.languages)
        assertEquals(emptyList<String>(), files())
    }

    @Test
    fun `a killed offer recording is deleted on next start and never becomes a second note`() {
        settings.update { it.copy(onboarded = true) }
        core.transcript = Transcript("Saved.", "en")
        core.foreignLanguage = "de"
        val check = dictation.transcribe(recordWithSeconds(4))!!
        assertTrue(dictation.checkForeign(check))
        assertTrue(files().isNotEmpty())

        // Simulate process death and fresh start.
        val restarted = start()
        core.transcript = Transcript("Duplicate!", "de")
        restarted.rescue()
        assertEquals(listOf("Saved."), notes.notes.value!!.map { it.text })
        assertEquals(emptyList<String>(), files())
    }

    @Test
    fun `next dictation ends an open offer and ignores a late check`() {
        settings.update { it.copy(onboarded = true) }
        core.transcript = Transcript("First.", "en")
        core.foreignLanguage = "de"
        val lateCheck = dictation.transcribe(recordWithSeconds(4))!!
        // Start a second dictation before the first check comes back.
        val second = dictation.onRecordingStarted(startedAt = 2, OfferSurface.Keyboard)
        assertFalse(dictation.checkForeign(lateCheck))
        assertNull(dictation.state.value.offer)
        second.recording.append(ShortArray(4 * Dictation.SAMPLE_RATE))
        dictation.onTranscribing()
        core.transcript = Transcript("Second.", "en")
        val secondCheck = dictation.transcribe(second)!!
        assertTrue(dictation.checkForeign(secondCheck))
        assertEquals(OfferSurface.Keyboard, dictation.state.value.offer!!.surface)

        // Starting a third dictation closes the open offer and deletes its recording.
        dictation.onRecordingStarted(startedAt = 3)
        assertNull(dictation.state.value.offer)
        assertEquals(emptyList<String>(), files())
    }

    @Test
    fun `deleting all notes also ends an open offer and deletes its recording`() {
        settings.update { it.copy(onboarded = true) }
        core.transcript = Transcript("First.", "en")
        core.foreignLanguage = "de"
        val check = dictation.transcribe(recordWithSeconds(4))!!
        assertTrue(dictation.checkForeign(check))
        assertTrue(files().isNotEmpty())

        dictation.deleteAll()
        assertNull(dictation.state.value.offer)
        assertEquals(emptyList<Any>(), notes.notes.value)
        assertEquals(emptyList<String>(), files())
    }

    /** Accepted, but the download waits for a connection. */
    private fun acceptWithoutConnection(text: String = "Wrong.") {
        settings.update { it.copy(onboarded = true) }
        core.transcript = Transcript(text, "en")
        core.foreignLanguage = "de"
        core.downloadFailure = DownloadFailure.Network
        assertTrue(dictation.checkForeign(dictation.transcribe(recordWithSeconds(4))!!))
        dictation.acceptOffer()
        dictation.onPacksChanged(packs.state.value)
    }

    private fun connectAgain(dictation: Dictation = this.dictation) {
        core.downloadFailure = null
        core.transcript = Transcript("Richtig.", "de")
        dictation.retryOffer()
        dictation.onPacksChanged(packs.state.value)
    }

    @Test
    fun `an accepted job survives the next dictation and corrects only its own note`() {
        acceptWithoutConnection()
        core.transcript = Transcript("Second.", "en")
        core.foreignLanguage = ""
        val second = recordWithSeconds(4)
        assertNotNull(dictation.state.value.offer)
        dictation.onTranscribing()
        assertNull("one job at a time", dictation.transcribe(second))

        connectAgain()
        assertEquals(setOf("Second.", "Richtig."), notes.notes.value!!.map { it.text }.toSet())
        assertEquals(emptyList<String>(), files())
    }

    @Test
    fun `a note that was changed keeps its text and the correction is a new note`() {
        acceptWithoutConnection()
        notes.setText(notes.notes.value!!.single().id, "My words.")

        connectAgain()
        assertEquals(setOf("My words.", "Richtig."), notes.notes.value!!.map { it.text }.toSet())
        assertNull((dictation.state.value.offer!!.step as OfferStep.Done).previous)
    }

    @Test
    fun `an accepted job goes on after the app was closed`() {
        acceptWithoutConnection()
        val restarted = start()
        restarted.rescue()
        assertEquals("never a second note", 1, notes.notes.value!!.size)

        core.downloadFailure = null
        core.transcript = Transcript("Richtig.", "de")
        restarted.resume()
        restarted.onPacksChanged(packs.state.value)
        assertEquals("Richtig.", notes.notes.value!!.single().text)
        assertEquals(emptyList<String>(), files())
    }

    @Test
    fun `a job that is a day old is deleted`() {
        acceptWithoutConnection()
        now += DAY + 1
        val later = start()
        later.resume()
        assertNull(later.state.value.offer)
        assertEquals(emptyList<String>(), files())
    }

    @Test
    fun `a reading that fails keeps the note and can be tried again`() {
        acceptWithoutConnection()
        core.downloadFailure = null
        core.transcript = Transcript("", "")
        dictation.retryOffer()
        dictation.onPacksChanged(packs.state.value)
        assertEquals(OfferStep.Failed, dictation.state.value.offer!!.step)
        assertEquals("Wrong.", notes.notes.value!!.single().text)

        core.transcript = Transcript("Richtig.", "de")
        dictation.retryOffer()
        assertEquals("Richtig.", notes.notes.value!!.single().text)
        assertEquals(emptyList<String>(), files())
    }

    @Test
    fun `a deleted note does not come back with the correction`() {
        acceptWithoutConnection()
        val id = notes.notes.value!!.single().id
        notes.delete(id)
        dictation.forget(id)

        connectAgain()
        assertEquals(emptyList<Any>(), notes.notes.value)
        assertNull(dictation.state.value.offer)
        assertEquals(emptyList<String>(), files())
    }

    @Test
    fun `removing the language ends its job, also after a restart`() {
        acceptWithoutConnection()
        packs.remove("de")
        val restarted = start()
        restarted.resume()
        assertNull(restarted.state.value.offer)
        assertFalse("de" in settings.settings.value.languages)
        assertEquals(emptyList<String>(), files())
    }

    private fun recordWithSeconds(seconds: Int, dictation: Dictation = this.dictation) =
        dictation.onRecordingStarted(startedAt = 1).also {
            it.recording.append(ShortArray(seconds * Dictation.SAMPLE_RATE) { 1_000 })
        }

    private companion object {
        const val DAY = 24 * 60 * 60 * 1000L
    }
}
