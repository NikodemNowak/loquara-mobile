package io.loquara.mobile.speech

data class Transcript(val text: String, val language: String)

/** What the user could do to be understood better, while they speak. */
enum class SoundAdvice {
    /** The microphone delivers nothing at all, e.g. another app holds it. */
    Silent,
    TooQuiet,
    TooNoisy,
    TooLoud
}

/**
 * What a stream made of the samples pushed last.
 *
 * @property phrases new pieces of text; the ones before never change
 * @property tentative what follows all pieces so far and may still change
 */
data class StreamUpdate(val phrases: List<String>, val tentative: String, val advice: SoundAdvice?)

/** Recognizes while somebody speaks. Used from one thread at a time. */
interface SpeechStream : AutoCloseable {
    /** Takes 16 kHz mono samples and does not wait for their recognition. */
    fun push(samples: FloatArray): StreamUpdate

    /** Blocks until the rest is recognized and returns the whole text. Only [close] may follow. */
    fun finish(): Transcript

    /** Blocks until the recognition has stopped. */
    override fun close()
}

enum class DownloadFailure { Cancelled, Network, Storage, Other }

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

    /** Loads what the next [transcribe] with the same languages needs. */
    fun preload(languages: List<String>)

    /** Frees the model; the next recognition loads it again. */
    fun unload()

    /** With several [languages] the spoken one is detected. */
    fun transcribe(samples: FloatArray, languages: List<String>, vocabulary: List<String>): Transcript

    /** The likeliest of the [languages] should come first, because its text shows up sooner. */
    fun openStream(languages: List<String>, vocabulary: List<String>): SpeechStream
}
