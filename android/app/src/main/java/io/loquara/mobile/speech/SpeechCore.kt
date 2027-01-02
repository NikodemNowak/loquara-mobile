package io.loquara.mobile.speech

import androidx.annotation.StringRes
import io.loquara.mobile.R

data class Transcript(val text: String, val language: String)

/** What the user could do to be understood better, while they speak. */
enum class SoundAdvice(@StringRes val message: Int) {
    /** The microphone delivers nothing at all, e.g. another app holds it. */
    Silent(R.string.advice_silent),
    TooQuiet(R.string.advice_too_quiet),
    TooNoisy(R.string.advice_too_noisy),
    TooLoud(R.string.advice_too_loud)
}

/**
 * What a stream made of the samples pushed last.
 *
 * @property phrases new pieces of text; the ones before never change
 * @property tentative what follows all pieces so far and may still change
 * @property waiting seconds of sound that wait for their recognition, in memory
 * @property parts the pieces so far as finished parts, every few minutes
 */
data class StreamUpdate(
    val phrases: List<String>,
    val tentative: String,
    val advice: SoundAdvice?,
    val waiting: Float = 0f,
    val parts: List<Part> = emptyList()
)

/**
 * A part of a long text that is done with: a new stream can go on after it.
 *
 * @property end the number of samples from the beginning up to its end
 * @property continues true when the next part follows after a language switch and joins with a space
 */
data class Part(val text: String, val language: String, val end: Long, val continues: Boolean = false)

/** Recognizes while somebody speaks. Used from one thread at a time. */
interface SpeechStream : AutoCloseable {
    /** Takes 16 kHz mono samples and does not wait for their recognition. */
    fun push(samples: FloatArray): StreamUpdate

    /** Blocks until all is recognized. Returns the whole text. Only [close] may follow. */
    fun finish(): Transcript

    /** Blocks until the recognition has stopped. */
    override fun close()
}

enum class DownloadFailure(@StringRes val message: Int) {
    Cancelled(R.string.error_download),
    Network(R.string.error_network),
    Storage(R.string.error_storage),
    Other(R.string.error_download)
}

class DownloadException(val failure: DownloadFailure) : Exception(failure.name)

/** Return false to cancel the download. */
fun interface DownloadProgress {
    fun onProgress(done: Long, total: Long): Boolean
}

/** Speech recognition on this device. Calls block, so keep them off the main thread. */
interface SpeechCore {
    fun catalogue(): Catalogue

    fun installedPacks(): Set<String>

    /** @throws DownloadException */
    fun download(pack: String, progress: DownloadProgress)

    fun remove(pack: String)

    /** Loads what the next stream with the same languages needs. */
    fun preload(languages: List<String>)

    /** Frees the model; the next recognition loads it again. */
    fun unload()

    /**
     * With several [languages] the spoken one is detected. The likeliest should come first, because its text
     * shows up sooner.
     */
    fun openStream(languages: List<String>, vocabulary: List<String>): SpeechStream

    /**
     * Code of a language outside [languages] that was clearly spoken in [samples] (16 kHz mono),
     * or null when unsure.
     */
    fun foreignLanguage(samples: FloatArray, languages: List<String>): String?
}
