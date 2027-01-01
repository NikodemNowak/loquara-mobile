package io.loquara.mobile.dictation

import androidx.annotation.StringRes
import io.loquara.mobile.R
import io.loquara.mobile.notes.Note
import io.loquara.mobile.notes.NoteStore
import io.loquara.mobile.notes.VoiceTrace
import io.loquara.mobile.settings.SettingsStore
import io.loquara.mobile.speech.LanguagePacks
import io.loquara.mobile.speech.SoundAdvice
import io.loquara.mobile.speech.SpeechCore
import io.loquara.mobile.speech.SpeechStream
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
    RecognitionFailed(R.string.error_recognition)
}

/**
 * @property startedAt when recording began, from [android.os.SystemClock.elapsedRealtime]
 * @property phrases text recognized so far, in pieces that stay as they are
 * @property tentative what follows them and may still change
 * @property error why the last dictation failed, until dismissed or the next one starts
 * @property lastNote the note made by the last dictation
 * @property isCopied whether that note went to the clipboard by itself
 * @property canRestore the last dictation was thrown away, but can still be brought back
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
    val canRestore: Boolean = false
)

/** The one dictation of the app, whichever of its parts (screen, keyboard, tile) started it. */
class Dictation(
    private val core: SpeechCore,
    private val packs: LanguagePacks,
    private val settings: SettingsStore,
    private val notes: NoteStore,
    private val copy: (String) -> Unit,
    private val clock: () -> Long = System::currentTimeMillis
) {
    private val current = MutableStateFlow(DictationState())
    val state: StateFlow<DictationState> = current.asStateFlow()

    /** Of the whole recording, for the trace of the note. */
    private val levels = ArrayList<Float>()
    private val loudness = MutableStateFlow(0f)

    /** How loud the user speaks right now, from 0 to 1. */
    val level: StateFlow<Float> = loudness.asStateFlow()

    @Volatile
    private var live: LiveText? = null

    /** What the user threw away, as it was then. */
    private class Discarded(val state: DictationState, val levels: List<Float>, val target: Any?)

    private var discarded: Discarded? = null

    /** Text for the keyboard to insert. */
    val pending = PendingText()

    /** Returns what shows the words while they are spoken. It wants every sound and to be closed. */
    fun onRecordingStarted(startedAt: Long): LiveText {
        synchronized(levels) { levels.clear() }
        loudness.value = 0f
        current.value = DictationState(Phase.Recording, startedAt)
        return LiveText(::openStream, ::onLiveText).also { live = it }
    }

    fun onSound(samples: ShortArray) {
        val level = Recorder.loudness(samples)
        synchronized(levels) { levels += level }
        loudness.value = level
    }

    fun onDiscarded(canRestore: Boolean = false) {
        if (canRestore) discarded = Discarded(current.value, synchronized(levels) { levels.toList() }, pending.target)
        current.value = DictationState(canRestore = canRestore)
    }

    /** The user wants it back in another field, [target]. */
    fun redirectDiscarded(target: Any) {
        discarded = discarded?.let { Discarded(it.state, it.levels, target) }
    }

    /** The user may want it back after all: what they did next is over. */
    fun onOffered() = current.update { it.copy(canRestore = true) }

    /** From here on it goes the way of any finished dictation. */
    fun onRestored() {
        val restored = discarded ?: return
        discarded = null
        synchronized(levels) {
            levels.clear()
            levels += restored.levels
        }
        pending.expect(restored.target)
        current.value = restored.state
        onTranscribing()
    }

    /** Nobody wanted it back. */
    fun onGone() {
        discarded = null
        current.update { it.copy(canRestore = false) }
    }

    fun onTranscribing() = current.update { it.copy(phase = Phase.Transcribing, advice = null) }

    private fun openStream(): SpeechStream {
        val languages = packs.usableLanguages()
        // Most people go on in the language they spoke last.
        val last = notes.notes.value?.firstOrNull()?.language
        return core.openStream(languages.sortedBy { it != last }, settings.settings.value.vocabulary)
    }

    private fun onLiveText(source: LiveText, phrases: List<String>, tentative: String, advice: SoundAdvice?) {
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

    fun dismissError() = current.update { it.copy(error = null) }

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
        // A failure shows up again, with an explanation, when the recording is transcribed.
        runCatching { core.preload(packs.usableLanguages()) }
    }

    /** Turns [samples] (16 kHz mono) into a note. Blocks. */
    fun transcribe(samples: FloatArray) {
        val languages = packs.usableLanguages()
        if (languages.isEmpty()) return fail(DictationError.NoLanguage)
        val transcript = try {
            core.transcribe(samples, languages, settings.settings.value.vocabulary)
        } catch (_: IllegalStateException) {
            return fail(DictationError.RecognitionFailed)
        }
        val text = transcript.text.trim()
        if (text.isEmpty()) return fail(DictationError.NoSpeech)
        val note = notes.add(
            Note(
                id = 0,
                text = text,
                createdAt = clock(),
                durationMs = samples.size * 1000L / SAMPLE_RATE,
                language = transcript.language,
                trace = VoiceTrace.of(synchronized(levels) { levels.toList() })
            )
        )
        val hasField = pending.target != null
        pending.offer(note.id, text, clock())
        current.value = DictationState(lastNote = note, isCopied = !hasField && copyByItself(text))
    }

    /** Text that could not get into its field goes to the clipboard after all. */
    fun onFieldTried() {
        val note = current.value.lastNote ?: return
        if (current.value.isCopied || !pending.isWaiting.value || !copyByItself(note.text)) return
        current.update { if (it.lastNote == note) it.copy(isCopied = true) else it }
    }

    private fun copyByItself(text: String): Boolean {
        val isWanted = settings.settings.value.copyNotes
        if (isWanted) copy(text)
        return isWanted
    }

    companion object {
        const val SAMPLE_RATE = 16_000
    }
}
