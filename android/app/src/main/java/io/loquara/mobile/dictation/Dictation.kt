package io.loquara.mobile.dictation

import android.database.sqlite.SQLiteException
import android.util.Log
import androidx.annotation.StringRes
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.notes.Note
import io.loquara.mobile.notes.NoteStore
import io.loquara.mobile.notes.VoiceTrace
import io.loquara.mobile.settings.SettingsStore
import io.loquara.mobile.speech.Download
import io.loquara.mobile.speech.LanguagePacks
import io.loquara.mobile.speech.PacksState
import io.loquara.mobile.speech.SoundAdvice
import io.loquara.mobile.speech.SpeechCore
import io.loquara.mobile.speech.SpeechStream
import io.loquara.mobile.speech.Transcript
import java.io.IOException
import java.util.Locale
import java.util.concurrent.CancellationException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import org.json.JSONObject

enum class Phase(@StringRes val label: Int) {
    Idle(R.string.record_start),
    Recording(R.string.record_finish),
    Transcribing(R.string.record_transcribing)
}

enum class DictationError(@StringRes val message: Int) {
    /** The user has not allowed the microphone. */
    MicrophoneDenied(R.string.error_microphone_denied),

    /** Android does not let the app start the microphone from the background. */
    MicrophoneBlocked(R.string.error_microphone_blocked),

    /** The microphone could not be opened or stopped working. */
    MicrophoneFailed(R.string.error_microphone_failed),
    NoLanguage(R.string.error_no_language),

    /** The language is still downloading. */
    LanguageNotReady(R.string.languages_preparing),
    NoSpeech(R.string.error_no_speech),

    /** The recording is too long to be thrown away, and kept in case its language is added. */
    NothingRecognized(R.string.error_nothing_recognized),

    /** There is no room for the note. The recording is kept and tried again later. */
    NotSaved(R.string.error_not_saved),

    /** The recording is kept and tried again later. */
    RecognitionFailed(R.string.error_recognition)
}

/** Why a dictation ended by itself. Its text is a note like any other. */
enum class Ending(@StringRes val message: Int) {
    LimitReached(R.string.ending_limit),
    DiskFull(R.string.ending_disk_full),
    MicrophoneLost(R.string.ending_microphone_lost)
}

/**
 * @property startedAt when recording began, from [android.os.SystemClock.elapsedRealtime]
 * @property phrases text recognized so far, in pieces that stay as they are
 * @property tentative what follows them and may still change
 * @property error why the last dictation failed, until dismissed or the next one starts
 * @property lastNote the note made by the last dictation
 * @property isCopied whether that note went to the clipboard by itself
 * @property canRestore the last dictation was thrown away, but can still be brought back
 * @property isPaused the microphone is gone, for example during a call; recording goes on when it is back
 * @property minutesLeft for how much more sound there is room, once that is little
 * @property ending why the last dictation ended by itself, if it did
 * @property isRescuing the text of a recording that was cut off is being finished
 * @property hasRescued and now it is a note
 * @property offer a question about a language that was spoken but never chosen
 */
data class DictationState(
    val phase: Phase = Phase.Idle,
    val startedAt: Long = 0,
    val phrases: List<String> = emptyList(),
    val tentative: String = "",
    val advice: SoundAdvice? = null,
    val error: DictationError? = null,
    val lastNote: Note? = null,
    val isCopied: Boolean = false,
    val canRestore: Boolean = false,
    val isPaused: Boolean = false,
    val minutesLeft: Int? = null,
    val ending: Ending? = null,
    val isRescuing: Boolean = false,
    val hasRescued: Boolean = false,
    val offer: LanguageOffer? = null
)

/** The one dictation of the app, whichever of its parts (screen, keyboard, tile) started it. */
class Dictation(
    private val core: SpeechCore,
    private val packs: LanguagePacks,
    private val settings: SettingsStore,
    private val notes: NoteStore,
    private val recordings: RecordingFolder,
    private val copy: (String) -> Unit,
    private val background: CoroutineScope? = null,
    private val clock: () -> Long = System::currentTimeMillis,
    private val locale: () -> Locale = Locale::getDefault,
    private val isOnMobileData: () -> Boolean = { false }
) {
    private val current = MutableStateFlow(DictationState())
    val state: StateFlow<DictationState> = current.asStateFlow()

    /** Of the whole recording, for the trace of the note. */
    private var levels = Levels()
    private val loudness = MutableStateFlow(0f)

    /** How loud the user speaks right now, from 0 to 1. */
    val level: StateFlow<Float> = loudness.asStateFlow()

    @Volatile
    private var live: Take? = null

    /** What the user threw away, as it was then. */
    private class Discarded(val state: DictationState, val levels: Levels, val target: Any?)

    private var discarded: Discarded? = null

    /** The last text, until it is known whether its field took it. */
    private var offered: String? = null

    @Volatile
    private var rescued: Take? = null
    private val isRescuing = AtomicBoolean()

    /** The question, and after a yes the job of writing the recording down again. */
    private class ActiveOffer(
        val code: String,
        val recording: Recording,
        val noteId: Long?,
        val original: String?,
        val createdAt: Long,
        var deletionsBefore: Int,
        var isAccepted: Boolean = false,
        var acceptedAt: Long = 0,
        var addedByOffer: Boolean = false
    )

    private val offerLock = Any()
    private var activeOffer: ActiveOffer? = null

    @Volatile
    private var offerTake: Take? = null
    private val isReadingOffer = AtomicBoolean()

    /** Languages declined during this app process; kept in memory only. */
    private val declined = mutableSetOf<String>()

    /** Identifies the newest dictation so a late foreign-language check cannot touch a later one. */
    private val dictationNumber = AtomicInteger()

    @Volatile
    private var surface = OfferSurface.App

    /** Guards the moment in which a note is saved, so that none appears after everything was deleted. */
    private val saving = Any()

    /** Grows with every time that everything is deleted. */
    @Volatile
    private var deletions = 0

    /** As many as there were when the recording ended that is being transcribed. */
    @Volatile
    private var deletionsBefore = 0

    /** For how many minutes of sound there is room. */
    val minutesLeft: Int get() = recordings.minutesLeft

    /** Text for the keyboard to insert. */
    val pending = PendingText()

    /** Returns what takes the sound and turns it into text, for [transcribe] at the end. */
    fun onRecordingStarted(startedAt: Long, surface: OfferSurface = OfferSurface.App): Take {
        this.surface = surface
        dictationNumber.incrementAndGet()
        onNextDictation()
        levels = Levels()
        loudness.value = 0f
        show(DictationState(Phase.Recording, startedAt))
        // The recognition works for one at a time, and the user comes first.
        rescued?.cancel()
        return take(recordings.create(clock()))
    }

    /** An open question and a finished one are over. An accepted job goes on, but the user comes first. */
    private fun onNextDictation() {
        val step = current.value.offer?.step
        val isAccepted = synchronized(offerLock) { activeOffer?.isAccepted == true }
        if (!isAccepted || step is OfferStep.Done) endOffer() else offerTake?.cancel()
    }

    /** A new [state] of dictating leaves the offer as it is. */
    private fun show(state: DictationState) = current.update { state.copy(offer = it.offer) }

    private fun take(recording: Recording) = Take(recording, ::openStream, report = ::onLiveText).also { live = it }

    fun onSound(samples: ShortArray) {
        val level = Recorder.loudness(samples)
        levels.add(level)
        loudness.value = level
    }

    fun onPause(isPaused: Boolean) {
        if (isPaused) loudness.value = 0f
        current.update { if (it.phase == Phase.Recording) it.copy(isPaused = isPaused) else it }
    }

    fun onRoom(minutes: Int?) =
        current.update { if (it.phase == Phase.Recording) it.copy(minutesLeft = minutes) else it }

    /** The recording stops before its end, without the user. It becomes a note with the next [rescue]. */
    fun onInterrupted() {
        show(DictationState())
    }

    fun onDiscarded(canRestore: Boolean = false) {
        if (canRestore) discarded = Discarded(current.value, levels, pending.target)
        show(DictationState(canRestore = canRestore))
    }

    /** The user wants it back in another field, [target]. */
    fun redirectDiscarded(target: Any) {
        discarded = discarded?.let { Discarded(it.state, it.levels, target) }
    }

    /** The user may want it back after all: what they did next is over. */
    fun onOffered() = current.update { it.copy(canRestore = true) }

    /** From here on it goes the way of any finished dictation. */
    fun onRestored(recording: Recording): Take {
        discarded?.let {
            levels = it.levels
            pending.expect(it.target)
            show(it.state)
        }
        discarded = null
        onTranscribing()
        return take(recording)
    }

    /** Nobody wanted it back. */
    fun onGone() {
        discarded = null
        current.update { it.copy(canRestore = false) }
    }

    fun onTranscribing() {
        deletionsBefore = deletions
        current.update { it.copy(phase = Phase.Transcribing, advice = null, isPaused = false, minutesLeft = null) }
    }

    /** @param language the one spoken so far, if any */
    private fun openStream(language: String?): SpeechStream {
        val usable = packs.usableLanguages()
        val languages = if (language in usable) listOfNotNull(language) else usable
        // Most people go on in the language they spoke last.
        val last = notes.notes.value?.firstOrNull()?.language
        return core.openStream(languages.sortedBy { it != last }, settings.settings.value.vocabulary)
    }

    private fun onLiveText(source: Take, phrases: List<String>, tentative: String, advice: SoundAdvice?) {
        // Something may still come from a recording that is over.
        if (source !== live) return
        current.update {
            if (it.phase != Phase.Recording) return@update it
            it.copy(phrases = phrases, tentative = tentative, advice = advice)
        }
    }

    fun fail(error: DictationError) {
        current.update { DictationState(error = error, canRestore = it.canRestore, offer = it.offer) }
    }

    /** The user has seen what went wrong or came to an end. */
    fun dismiss() = current.update { it.copy(error = null, ending = null, hasRescued = false) }

    /** Forgets the outcome if it is this note. */
    fun forget(noteId: Long) {
        pending.forget(noteId)
        // The card of a finished correction shows the text of that note.
        if ((current.value.offer?.step as? OfferStep.Done)?.noteId == noteId) endOffer()
        current.update { if (it.lastNote?.id == noteId) it.copy(lastNote = null) else it }
    }

    /** Forgets the outcome, whatever it is. */
    fun forgetOutcome() {
        pending.clear()
        current.update { it.copy(lastNote = null) }
    }

    /** Loads the model while the user speaks, so that they do not wait for it later. Blocks. */
    fun prepare() {
        // A failure shows up again, with an explanation, at the end.
        runCatching { core.preload(packs.usableLanguages()) }
    }

    /**
     * Turns the complete recording of [take] into a note and delivers it right away.
     * Returns work for [checkForeign] to run afterwards in the background, if any.
     */
    fun transcribe(take: Take, ending: Ending? = null): ForeignCheck? {
        val recording = take.recording
        val number = dictationNumber.get()
        val before = deletionsBefore
        val checkSurface = surface
        val languages = packs.usableLanguages()
        if (languages.isEmpty()) {
            leave(recording, before)
            fail(DictationError.NoLanguage)
            return null
        }
        val transcript = try {
            take.finish()
        } catch (e: IllegalStateException) {
            Log.e("Loquara", "No text from a recording", e)
            recording.onTry(clock())
            leave(recording, before)
            fail(DictationError.RecognitionFailed)
            return null
        }
        val createdAt = clock()
        val chosen = settings.settings.value.languages
        // One job at a time.
        val isFree = synchronized(offerLock) { activeOffer?.isAccepted != true }
        val canAsk = isFree && settings.settings.value.onboarded && recording.durationMs >= MIN_FOREIGN_MS
        val text = transcript.text.trim()
        if (text.isEmpty()) {
            val keepForCheck = canAsk && deletions == before
            val error = onNothingRecognized(recording, languages, before, keepForCheck)
            fail(error)
            if (!keepForCheck) return null
            recording.setOffer(true)
            return ForeignCheck(number, recording, null, chosen, checkSurface, before, createdAt, null)
        }
        val keepForCheck = canAsk && deletions == before
        val note = try {
            add(recording, transcript, createdAt, levels, before, deleteRecording = !keepForCheck)
        } catch (e: SQLiteException) {
            Log.e("Loquara", "The note is not saved", e)
            recording.onTry(createdAt)
            leave(recording, before)
            // At least it arrives where it is needed now.
            offer(NO_NOTE, text)
            fail(DictationError.NotSaved)
            return null
        }
        if (note == null) {
            if (keepForCheck) recording.delete()
            show(DictationState())
            return null
        }
        show(DictationState(lastNote = note, isCopied = offer(note.id, text), ending = ending))
        if (!keepForCheck) return null
        recording.setOffer(true)
        return ForeignCheck(number, recording, note.id, chosen, checkSurface, before, createdAt, text)
    }

    /** Asks the core whether [check] sounded like a language outside the user's choices. Blocks. */
    fun checkForeign(check: ForeignCheck): Boolean {
        if (isStale(check)) {
            discardCheck(check, keepAsNothingRecognized = false)
            return false
        }
        val samples = firstMinute(check.recording)
        val code = try {
            core.foreignLanguage(samples, check.languages)
        } catch (e: IllegalStateException) {
            Log.w("Loquara", "Could not check for another language", e)
            null
        }
        if (code == null || isStale(check) || !canOffer(code)) {
            discardCheck(check, keepAsNothingRecognized = check.noteId == null)
            return false
        }
        val language = packs.catalogue.language(code)
        if (language == null) {
            discardCheck(check, keepAsNothingRecognized = check.noteId == null)
            return false
        }
        val installed = packs.state.value.installed ?: core.installedPacks()
        val missing = packs.catalogue.missingPacks(listOf(code), installed)
        val bytes = packs.catalogue.downloadBytes(missing, installed)
        val offer = LanguageOffer(
            code = code,
            languageName = offerLanguageName(language, locale()),
            downloadBytes = bytes,
            surface = check.surface,
            step = OfferStep.Asking,
            isOnMobileData = bytes > 0 && isOnMobileData()
        )
        synchronized(offerLock) {
            if (isStale(check)) {
                check.recording.delete()
                return false
            }
            activeOffer = ActiveOffer(
                code,
                check.recording,
                check.noteId,
                check.original,
                check.createdAt,
                check.deletionsBefore
            )
        }
        current.update {
            if (it.phase != Phase.Idle) return@update it
            val error =
                if (it.error == DictationError.NothingRecognized || it.error == DictationError.NoSpeech) {
                    null
                } else {
                    it.error
                }
            it.copy(error = error, offer = offer)
        }
        if (current.value.offer == null) {
            endOffer()
            return false
        }
        return true
    }

    private fun isStale(check: ForeignCheck) = check.number != dictationNumber.get() ||
        current.value.phase != Phase.Idle ||
        deletions != check.deletionsBefore ||
        !settings.settings.value.onboarded

    private fun canOffer(code: String): Boolean {
        if (code.isEmpty()) return false
        val isDeclined = synchronized(offerLock) { code in declined }
        if (isDeclined) return false
        if (code in settings.settings.value.languages) return false
        if (code in packs.usableLanguages()) return false
        return true
    }

    private fun discardCheck(check: ForeignCheck, keepAsNothingRecognized: Boolean) {
        if (keepAsNothingRecognized &&
            check.recording.durationMs >= Discarding.WORTH_RESTORING_MS &&
            deletions == check.deletionsBefore
        ) {
            check.recording.setOffer(false)
            leave(check.recording, check.deletionsBefore)
        } else {
            check.recording.delete()
        }
    }

    /** Yes: adds the language, downloads it if needed, and reads the recording again. */
    fun acceptOffer() {
        val active = synchronized(offerLock) {
            val active = activeOffer ?: return
            if (current.value.offer?.step !is OfferStep.Asking || active.isAccepted) return
            active.addedByOffer = active.code !in settings.settings.value.languages
            active.isAccepted = true
            active.acceptedAt = clock()
            active
        }
        // Both write files, which the screen must not wait for.
        inBackground {
            keep(active)
            if (synchronized(offerLock) { activeOffer !== active }) return@inBackground
            packs.add(listOf(active.code))
            updateOfferStep(OfferStep.Downloading(percent = null))
            onPacksChanged(packs.state.value)
        }
    }

    /** So that the job goes on after the app was closed. */
    private fun keep(active: ActiveOffer) {
        val offer = current.value.offer ?: return
        val job = JSONObject()
            .put("code", active.code)
            .put("createdAt", active.createdAt)
            .put("at", active.acceptedAt)
            .put("added", active.addedByOffer)
            .put("bytes", offer.downloadBytes)
        active.noteId?.let { job.put("note", it) }
        active.original?.let { job.put("text", it) }
        synchronized(offerLock) { if (activeOffer === active) active.recording.setJob(job) }
    }

    /** Takes up the job that was accepted before the app was closed. Blocks. */
    fun resume() {
        val (recording, job) = recordings.takeJob(clock() - JOB_MS) ?: return
        val code = job.getString("code")
        val language = packs.catalogue.language(code)
        val active = ActiveOffer(
            code,
            recording,
            if (job.has("note")) job.getLong("note") else null,
            if (job.has("text")) job.getString("text") else null,
            job.getLong("createdAt"),
            deletions,
            isAccepted = true,
            acceptedAt = job.getLong("at"),
            addedByOffer = job.getBoolean("added")
        )
        val isTaken = synchronized(offerLock) {
            if (language == null || activeOffer != null) return@synchronized false
            activeOffer = active
            true
        }
        if (!isTaken || language == null) return recording.close()
        val offer = LanguageOffer(
            code,
            offerLanguageName(language, locale()),
            job.getLong("bytes"),
            OfferSurface.App,
            OfferStep.Downloading(percent = null)
        )
        current.update { it.copy(offer = offer) }
        if (code !in settings.settings.value.languages) return endOffer()
        packs.downloadMissing()
        advance()
    }

    /** Tries a failed download or reading again. */
    fun retryOffer() {
        when (val step = current.value.offer?.step) {
            is OfferStep.Downloading -> {
                if (step.failure == null) return
                updateOfferStep(OfferStep.Downloading(percent = null))
                packs.downloadMissing()
            }

            OfferStep.Failed -> {
                updateOfferStep(OfferStep.Downloading(percent = null))
                advance()
            }

            else -> Unit
        }
    }

    /** No, for the rest of this app process. Also cancels a download that the yes started. */
    fun declineOffer() {
        val removeCode = synchronized(offerLock) {
            val active = activeOffer ?: return
            declined += active.code
            active.code.takeIf { active.addedByOffer && current.value.offer?.step is OfferStep.Downloading }
        }
        endOffer()
        if (removeCode != null) inBackground { packs.remove(removeCode) }
    }

    /** Closes the offer and deletes its kept recording. */
    fun endOffer() {
        val removed = synchronized(offerLock) {
            activeOffer.also { activeOffer = null }
        }
        offerTake?.cancel()
        current.update { if (it.offer != null) it.copy(offer = null) else it }
        // A reading that still runs deletes it itself.
        if (removed != null && !isReadingOffer.get()) inBackground { removed.recording.delete() }
    }

    private fun inBackground(work: () -> Unit) {
        val scope = background
        if (scope != null) scope.launch { work() } else work()
    }

    /** Puts the note back as it was before it was corrected. */
    fun undoOffer() {
        val done = current.value.offer?.step as? OfferStep.Done ?: return
        endOffer()
        inBackground {
            val note = notes.find(done.noteId) ?: return@inBackground
            // What the user changed since then is theirs.
            if (note.text != done.text) return@inBackground
            val previous = done.previous
            if (previous == null) notes.delete(note.id) else notes.correct(note.id, previous.text, previous.language)
            current.update { if (it.lastNote?.id == note.id) it.copy(lastNote = previous) else it }
        }
    }

    fun copyOffer() {
        val done = current.value.offer?.step as? OfferStep.Done ?: return
        copy(done.text)
        current.update { if (it.lastNote?.id == done.noteId) it.copy(isCopied = true) else it }
    }

    fun onPacksChanged(state: PacksState) {
        val offer = current.value.offer ?: return
        if (offer.step !is OfferStep.Downloading) return
        if (offer.code !in settings.settings.value.languages) return endOffer()
        when (val download = packs.downloadOf(offer.code, state)) {
            is Download.Running ->
                updateOfferStep(OfferStep.Downloading(percent = (download.fraction * 100).toInt()))

            Download.Waiting -> updateOfferStep(OfferStep.Downloading(percent = null))

            is Download.Failed ->
                updateOfferStep(OfferStep.Downloading(offer.step.percent, download.failure))

            null -> advance()
        }
    }

    /** Writes the recording of an accepted job down again, as soon as its language is there and nobody dictates. */
    fun advance() {
        val active = synchronized(offerLock) { activeOffer } ?: return
        if (!active.isAccepted || current.value.phase != Phase.Idle) return
        val step = current.value.offer?.step
        if (step !is OfferStep.Downloading && step != OfferStep.Reading) return
        if (clock() - active.acceptedAt > JOB_MS) return endOffer()
        if (active.code !in settings.settings.value.languages) return endOffer()
        if (active.code !in packs.usableLanguages()) return
        if (!isReadingOffer.compareAndSet(false, true)) return
        updateOfferStep(OfferStep.Reading)
        inBackground { readAgain(active) }
    }

    /** Reads the kept recording with the added language first. Blocks. */
    private fun readAgain(active: ActiveOffer) {
        val take = Take(
            active.recording,
            open = { _ ->
                val others = packs.usableLanguages().filter { it != active.code }
                core.openStream(listOf(active.code) + others, settings.settings.value.vocabulary)
            },
            fromStart = true,
            report = { _, _, _, _ -> }
        )
        offerTake = take
        var isInterrupted = false
        try {
            // One that began just now has not seen it.
            if (current.value.phase != Phase.Idle) take.cancel()
            val transcript = take.finish()
            val text = transcript.text.trim()
            when {
                !isWanted(active) -> Unit

                text.isEmpty() -> updateOfferStep(OfferStep.Failed)

                else -> correct(active, transcript, text)
            }
        } catch (_: CancellationException) {
            isInterrupted = true
        } catch (e: IllegalStateException) {
            Log.e("Loquara", "Could not read recording again", e)
            updateOfferStep(OfferStep.Failed)
        } catch (e: IOException) {
            Log.e("Loquara", "Could not read recording again", e)
            updateOfferStep(OfferStep.Failed)
        } catch (e: SQLiteException) {
            Log.e("Loquara", "Could not save corrected note", e)
            updateOfferStep(OfferStep.Failed)
        } finally {
            offerTake = null
            isReadingOffer.set(false)
            if (!isWanted(active)) active.recording.delete()
        }
        // The dictation that interrupted it may be over already.
        if (isInterrupted) advance()
    }

    private fun isWanted(active: ActiveOffer) =
        synchronized(offerLock) { activeOffer === active } && deletions == active.deletionsBefore

    /** The note gets the new text, unless somebody changed it. Then the new text is a note of its own. */
    private fun correct(active: ActiveOffer, transcript: Transcript, text: String) {
        val done = synchronized(saving) {
            if (deletions != active.deletionsBefore) return
            val note = active.noteId?.let(notes::find)
            // The user deleted it: nothing of what was said comes back.
            if (active.noteId != null && note == null) return endOffer()
            if (note != null && note.text == active.original) {
                notes.correct(note.id, text, transcript.language)
                current.update {
                    if (it.lastNote?.id != note.id) return@update it
                    it.copy(lastNote = note.copy(text = text, language = transcript.language))
                }
                OfferStep.Done(text, note.id, previous = note, original = active.original)
            } else {
                val added = notes.add(
                    Note(
                        id = 0,
                        text = text,
                        createdAt = active.createdAt,
                        durationMs = active.recording.durationMs,
                        language = transcript.language,
                        trace = VoiceTrace.of(levelsOf(active.recording).toList())
                    )
                )
                // There was no note yet, so this one is what was just said.
                if (active.noteId == null) {
                    current.update { if (it.phase == Phase.Idle) it.copy(lastNote = added) else it }
                }
                OfferStep.Done(text, added.id, original = active.original)
            }
        }
        synchronized(offerLock) { if (activeOffer === active) activeOffer = null }
        active.recording.delete()
        updateOfferStep(done)
    }

    private fun updateOfferStep(step: OfferStep) = current.update {
        val offer = it.offer ?: return@update it
        it.copy(offer = offer.copy(step = step))
    }

    private fun firstMinute(recording: Recording): FloatArray {
        val count = minOf(recording.size, MAX_FOREIGN_SAMPLES.toLong()).toInt()
        if (count == 0) return FloatArray(0)
        val out = FloatArray(count)
        val chunk = ShortArray(SAMPLE_RATE)
        var offset = 0
        while (offset < count) {
            val read = recording.read(offset.toLong(), chunk)
            if (read == 0) break
            val take = minOf(read, count - offset)
            for (i in 0 until take) out[offset + i] = chunk[i] / Recorder.FULL_SCALE
            offset += take
        }
        return if (offset == count) out else out.copyOf(offset)
    }

    /** Returns whether the [text] went to the clipboard, because it is meant for no field. */
    private fun offer(id: Long, text: String): Boolean {
        val hasField = pending.target != null
        offered = text
        pending.offer(id, text, clock())
        return !hasField && copyByItself(text)
    }

    /** Text that could not get into its field goes to the clipboard after all. */
    fun onFieldTried() {
        val text = offered ?: return
        offered = null
        if (!pending.isWaiting.value || !copyByItself(text)) return
        current.update { if (it.lastNote?.text == text) it.copy(isCopied = true) else it }
    }

    private fun copyByItself(text: String): Boolean {
        val isWanted = settings.settings.value.copyNotes && LoquaraApp.fits(text)
        if (isWanted) copy(text)
        return isWanted
    }

    /** Only a slip is thrown away. */
    private fun onNothingRecognized(
        recording: Recording,
        languages: List<String>,
        before: Int,
        keepForCheck: Boolean = false
    ): DictationError {
        if (!Discarding.canRestore(recording.durationMs)) {
            if (!keepForCheck) recording.delete()
            return DictationError.NoSpeech
        }
        recording.setForeignTo(languages, clock())
        if (!keepForCheck) leave(recording, before)
        return DictationError.NothingRecognized
    }

    /** Returns null when everything was deleted since there were [before] deletions. */
    private fun add(
        recording: Recording,
        transcript: Transcript,
        createdAt: Long,
        levels: Levels,
        before: Int,
        deleteRecording: Boolean = true
    ): Note? {
        val note = Note(
            id = 0,
            text = transcript.text.trim(),
            createdAt = createdAt,
            durationMs = recording.durationMs,
            language = transcript.language,
            trace = VoiceTrace.of(levels.toList())
        )
        val saved = synchronized(saving) { if (deletions == before) notes.add(note) else null }
        // Not a moment earlier.
        if (deleteRecording) recording.delete()
        return saved
    }

    /** Finishes the text of recordings that were cut off, until the user dictates again. Blocks. */
    fun rescue() {
        if (!isRescuing.compareAndSet(false, true)) return
        try {
            while (current.value.phase == Phase.Idle) {
                val languages = packs.usableLanguages().ifEmpty { return }
                val now = clock()
                val leftover = recordings.takeLeftover(now) { it.isWorthTrying(now, languages) } ?: return
                rescue(leftover, languages)
            }
        } finally {
            isRescuing.set(false)
        }
    }

    private fun rescue(recording: Recording, languages: List<String>) {
        val before = deletions
        recording.onTry(clock())
        val take = Take(recording, ::openStream) { _, _, _, _ -> }
        rescued = take
        // One that began just now has not seen it.
        if (current.value.phase != Phase.Idle) take.cancel()
        current.update { if (it.phase == Phase.Idle) it.copy(isRescuing = true) else it }
        try {
            val transcript = take.finish()
            if (transcript.text.isBlank()) return failRescue(onNothingRecognized(recording, languages, before))
            add(recording, transcript, recording.endedAt, levelsOf(recording), before) ?: return
            current.update { if (it.phase == Phase.Idle) it.copy(hasRescued = true) else it }
        } catch (_: CancellationException) {
            recording.forgetTry()
            leave(recording, before)
        } catch (e: IllegalStateException) {
            Log.e("Loquara", "No text from a recording that was cut off", e)
            leave(recording, before)
            failRescue(DictationError.RecognitionFailed)
        } catch (e: SQLiteException) {
            Log.e("Loquara", "The note of a recording that was cut off is not saved", e)
            leave(recording, before)
            failRescue(DictationError.NotSaved)
        } finally {
            rescued = null
            current.update { it.copy(isRescuing = false) }
        }
    }

    private fun failRescue(error: DictationError) =
        current.update { if (it.phase == Phase.Idle) it.copy(error = error) else it }

    /** For the next time, unless it was to be deleted with everything else. */
    private fun leave(recording: Recording, before: Int) =
        if (deletions == before) recording.close() else recording.delete()

    private fun levelsOf(recording: Recording): Levels {
        val (levels, piece) = Levels() to ShortArray(SAMPLE_RATE / 10)
        var next = 0L
        while (true) {
            val count = recording.read(next, piece)
            if (count == 0) return levels
            levels.add(Recorder.loudness(piece, count))
            next += count
        }
    }

    /**
     * Deletes all notes and what would become one. Only a dictation in which the user still speaks stays; one that
     * is being transcribed ends without a note.
     */
    fun deleteAll() {
        pending.clear()
        endOffer()
        current.update { it.copy(offer = null) }
        synchronized(saving) {
            deletions++
            notes.deleteAll()
        }
        rescued?.cancel()
        recordings.clear()
    }

    companion object {
        const val SAMPLE_RATE = 16_000
        const val MAX_FOREIGN_SAMPLES = 60 * SAMPLE_RATE
        private const val MIN_FOREIGN_MS = 3_000L
        private const val NO_NOTE = 0L
        private const val JOB_MS = 24 * 60 * 60 * 1000L
    }
}
