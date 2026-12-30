package io.loquara.mobile.dictation

import io.loquara.mobile.notes.Note
import io.loquara.mobile.notes.NoteStore
import io.loquara.mobile.notes.VoiceTrace
import io.loquara.mobile.settings.SettingsStore
import io.loquara.mobile.speech.LanguagePacks
import io.loquara.mobile.speech.SpeechCore
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

enum class Phase { Idle, Recording, Transcribing }

enum class DictationError {
    /** The user has not allowed the microphone. */
    MicrophoneDenied,

    /** Android does not let the app start the microphone from the background. */
    MicrophoneBlocked,

    /** The microphone could not be opened or stopped working. */
    MicrophoneFailed,
    NoLanguage,

    /** The language is still downloading. */
    LanguageNotReady,
    NoSpeech,
    RecognitionFailed
}

/**
 * @property startedAt when recording began, from [android.os.SystemClock.elapsedRealtime]
 * @property error why the last dictation failed, until dismissed or the next one starts
 * @property lastNote the note made by the last dictation
 */
data class DictationState(
    val phase: Phase = Phase.Idle,
    val startedAt: Long = 0,
    val error: DictationError? = null,
    val lastNote: Note? = null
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

    private val loudness = MutableStateFlow<List<Float>>(emptyList())

    /** Loudness of the running recording, about 16 values a second, newest last. */
    val levels: StateFlow<List<Float>> = loudness.asStateFlow()

    /** Text for the keyboard to insert. */
    val pending = PendingText()

    fun onRecordingStarted(startedAt: Long) {
        loudness.value = emptyList()
        current.value = DictationState(Phase.Recording, startedAt)
    }

    fun onLevel(level: Float) = loudness.update { it + level }

    fun onDiscarded() = current.update { it.copy(phase = Phase.Idle) }

    fun onTranscribing() = current.update { it.copy(phase = Phase.Transcribing) }

    fun fail(error: DictationError) = current.update { it.copy(phase = Phase.Idle, error = error) }

    fun dismissError() = current.update { it.copy(error = null) }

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
                trace = VoiceTrace.of(loudness.value)
            )
        )
        if (settings.settings.value.copyNotes) copy(text)
        pending.offer(note.id, text, clock())
        current.value = DictationState(lastNote = note)
    }

    companion object {
        const val SAMPLE_RATE = 16_000
    }
}
