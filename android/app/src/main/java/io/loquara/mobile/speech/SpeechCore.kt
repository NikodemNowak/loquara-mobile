package io.loquara.mobile.speech

data class Transcript(val text: String, val language: String)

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
}
