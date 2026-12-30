package io.loquara.mobile.speech

import java.io.File
import org.json.JSONObject

/** The Rust core (crates/loquara-core), shared with the iOS app. */
class LoquaraCore(root: File) : SpeechCore {
    private val root = root.absolutePath.toByteArray()

    /** Never closed: it lives as long as the process and holds no model until one is needed. */
    private val handle by lazy { nativeOpen(this.root) }

    override fun catalogue(): Catalogue = Catalogue.parse(nativeCatalogue().decodeToString())

    override fun installedPacks(): Set<String> =
        nativeInstalledPacks(root).decodeToString().lines().filter { it.isNotEmpty() }.toSet()

    override fun download(pack: String, progress: DownloadProgress) {
        when (nativeDownload(root, pack.toByteArray(), progress)) {
            OK -> Unit
            CANCELLED -> throw DownloadException(DownloadFailure.Cancelled)
            NETWORK -> throw DownloadException(DownloadFailure.Network)
            STORAGE -> throw DownloadException(DownloadFailure.Storage)
            else -> throw DownloadException(DownloadFailure.Other)
        }
    }

    override fun remove(pack: String) {
        nativeUnload(handle)
        nativeRemove(root, pack.toByteArray())
    }

    override fun preload(languages: List<String>) = nativePreload(handle, languages.toLines())

    override fun unload() = nativeUnload(handle)

    override fun transcribe(samples: FloatArray, languages: List<String>, vocabulary: List<String>): Transcript {
        val json = nativeTranscribe(handle, samples, languages.toLines(), vocabulary.toLines())
        val result = JSONObject(json.decodeToString())
        return Transcript(result.getString("text"), result.getString("language"))
    }

    private fun List<String>.toLines() = joinToString("\n").toByteArray()

    private companion object {
        // Codes from loquara_core.h
        const val OK = 0
        const val CANCELLED = 2
        const val NETWORK = 3
        const val STORAGE = 4

        init {
            System.loadLibrary("loquara_core")
            System.loadLibrary("loquara_jni")
        }

        @JvmStatic external fun nativeCatalogue(): ByteArray

        @JvmStatic external fun nativeInstalledPacks(root: ByteArray): ByteArray

        @JvmStatic external fun nativeDownload(root: ByteArray, pack: ByteArray, progress: DownloadProgress): Int

        @JvmStatic external fun nativeRemove(root: ByteArray, pack: ByteArray): Int

        @JvmStatic external fun nativeOpen(root: ByteArray): Long

        @JvmStatic external fun nativePreload(handle: Long, languages: ByteArray)

        @JvmStatic external fun nativeUnload(handle: Long)

        @JvmStatic external fun nativeTranscribe(
            handle: Long,
            samples: FloatArray,
            languages: ByteArray,
            vocabulary: ByteArray
        ): ByteArray
    }
}
