package io.loquara.mobile.core

/** Called from native code on the downloading thread. */
fun interface DownloadProgressListener {
    fun onProgress(downloaded: Long, total: Long)
}

class LoquaraCore private constructor(private var handle: Long) : AutoCloseable {
    companion object {
        init {
            System.loadLibrary("loquara_core")
            System.loadLibrary("loquara_jni")
        }

        const val MODEL_KEY = "tinyasr-pl"
        const val WEIGHTS_FILE = "model.tzf"
        const val VAD_FILE = "silero_vad.onnx"

        fun load(asrPath: String, vadPath: String, threads: Int = 0): LoquaraCore =
            LoquaraCore(nativeLoad(asrPath, vadPath, threads))

        fun isInstalled(key: String, destDir: String): Boolean =
            nativeIsInstalled(key, destDir)

        fun download(key: String, destDir: String, listener: DownloadProgressListener? = null): Boolean =
            nativeDownload(key, destDir, listener)

        @JvmStatic external fun nativeVersion(): Int
        @JvmStatic private external fun nativeLoad(asrPath: String, vadPath: String, threads: Int): Long
        @JvmStatic private external fun nativeFree(handle: Long)
        @JvmStatic private external fun nativeSetLanguage(handle: Long, lang: String)
        @JvmStatic private external fun nativeSetContext(handle: Long, termsCsv: String)
        @JvmStatic private external fun nativeTranscribe(handle: Long, samples: FloatArray, beam: Int): String
        @JvmStatic private external fun nativeIsInstalled(key: String, destDir: String): Boolean
        @JvmStatic private external fun nativeDownload(
            key: String,
            destDir: String,
            listener: DownloadProgressListener?,
        ): Boolean
    }

    @Synchronized
    fun setLanguage(lang: String) {
        if (handle != 0L) nativeSetLanguage(handle, lang)
    }

    @Synchronized
    fun setContext(terms: List<String>) {
        if (handle != 0L) nativeSetContext(handle, terms.joinToString(", "))
    }

    @Synchronized
    fun transcribe(samples: FloatArray, beam: Int = 0): String {
        check(handle != 0L) { "Engine already closed" }
        return nativeTranscribe(handle, samples, beam)
    }

    @Synchronized
    override fun close() {
        if (handle != 0L) {
            nativeFree(handle)
            handle = 0L
        }
    }
}
