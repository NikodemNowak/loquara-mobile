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
import io.loquara.mobile.speech.LanguagePacks
import io.loquara.mobile.speech.SoundAdvice
import io.loquara.mobile.speech.SpeechCore
import io.loquara.mobile.speech.SpeechStream
import io.loquara.mobile.speech.Transcript
import java.util.concurrent.CancellationException
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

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
    val hasRescued: Boolean = false
)

/** The one dictation of the app, whichever of its parts (screen, keyboard, tile) started it. */
class Dictation(
    private val core: SpeechCore,
    private val packs: LanguagePacks,
    private val settings: SettingsStore,
    private val notes: NoteStore,
    private val recordings: RecordingFolder,
    private val copy: (String) -> Unit,
    private val clock: () -> Long = System::currentTimeMillis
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
    fun onRecordingStarted(startedAt: Long): Take {
        levels = Levels()
        loudness.value = 0f
        current.value = DictationState(Phase.Recording, startedAt)
        // The recognition works for one at a time, and the user comes first.
        rescued?.cancel()
        return take(recordings.create(clock()))
    }

    private fun take(recording: Recording) = Take(recording, ::openStream, ::onLiveText).also { live = it }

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
        current.value = DictationState()
    }

    fun onDiscarded(canRestore: Boolean = false) {
        if (canRestore) discarded = Discarded(current.value, levels, pending.target)
        current.value = DictationState(canRestore = canRestore)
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
            current.value = it.state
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
        current.update { DictationState(error = error, canRestore = it.canRestore) }
    }

    /** The user has seen what went wrong or came to an end. */
    fun dismiss() = current.update { it.copy(error = null, ending = null, hasRescued = false) }

    /** Forgets the outcome if it is this note. */
    fun forget(noteId: Long) {
        pending.forget(noteId)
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

    /** Turns the complete recording of [take] into a note. Blocks. */
    fun transcribe(take: Take, ending: Ending? = null) {
        val recording = take.recording
        val before = deletionsBefore
        val languages = packs.usableLanguages()
        if (languages.isEmpty()) {
            leave(recording, before)
            return fail(DictationError.NoLanguage)
        }
        val transcript = try {
            take.finish()
        } catch (e: IllegalStateException) {
            Log.e("Loquara", "No text from a recording", e)
            recording.onTry(clock())
            leave(recording, before)
            return fail(DictationError.RecognitionFailed)
        }
        val text = transcript.text.trim()
        if (text.isEmpty()) return fail(onNothingRecognized(recording, languages, before))
        val note = try {
            add(recording, transcript, clock(), levels, before)
        } catch (e: SQLiteException) {
            Log.e("Loquara", "The note is not saved", e)
            recording.onTry(clock())
            leave(recording, before)
            // At least it arrives where it is needed now.
            offer(NO_NOTE, text)
            return fail(DictationError.NotSaved)
        }
        if (note == null) {
            current.value = DictationState()
            return
        }
        current.value = DictationState(lastNote = note, isCopied = offer(note.id, text), ending = ending)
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
    private fun onNothingRecognized(recording: Recording, languages: List<String>, before: Int): DictationError {
        if (!Discarding.canRestore(recording.durationMs)) {
            recording.delete()
            return DictationError.NoSpeech
        }
        recording.setForeignTo(languages, clock())
        leave(recording, before)
        return DictationError.NothingRecognized
    }

    /** Returns null when everything was deleted since there were [before] deletions. */
    private fun add(recording: Recording, transcript: Transcript, createdAt: Long, levels: Levels, before: Int): Note? {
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
        recording.delete()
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
        synchronized(saving) {
            deletions++
            notes.deleteAll()
        }
        rescued?.cancel()
        recordings.clear()
    }

    companion object {
        const val SAMPLE_RATE = 16_000
        private const val NO_NOTE = 0L
    }
}
