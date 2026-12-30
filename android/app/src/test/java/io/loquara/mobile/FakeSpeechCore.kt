package io.loquara.mobile

import io.loquara.mobile.speech.Catalogue
import io.loquara.mobile.speech.DownloadException
import io.loquara.mobile.speech.DownloadFailure
import io.loquara.mobile.speech.DownloadProgress
import io.loquara.mobile.speech.SpeechCore
import io.loquara.mobile.speech.Transcript

val testCatalogue = Catalogue.parse(
    """{
        "languages": [
            {"code": "cs", "tag": "cs", "pack": "pl-cs-sk"},
            {"code": "en", "tag": "en", "pack": "en"},
            {"code": "pl", "tag": "pl", "pack": "pl-cs-sk"},
            {"code": "zh-Hans", "tag": "zh-Hans", "pack": "zh"},
            {"code": "zh-Hant", "tag": "zh-Hant", "pack": "zh"}
        ],
        "packs": [
            {"key": "en", "languages": ["en"], "downloadBytes": 30},
            {"key": "pl-cs-sk", "languages": ["pl", "cs", "sk"], "downloadBytes": 40},
            {"key": "zh", "languages": ["zh-Hans", "zh-Hant"], "downloadBytes": 50}
        ],
        "sharedDownloadBytes": 6
    }"""
)

class FakeSpeechCore(val installed: MutableSet<String> = mutableSetOf()) : SpeechCore {
    var downloadFailure: DownloadFailure? = null
    var duringDownload: () -> Unit = {}
    var transcript = Transcript("", "")
    var recognitionFails = false
    var heardLanguages: List<String>? = null
    var heardVocabulary: List<String>? = null
    val downloaded = mutableListOf<String>()

    override fun catalogue() = testCatalogue

    override fun installedPacks() = installed.toSet()

    override fun download(pack: String, progress: DownloadProgress) {
        progress.onProgress(50, 100)
        duringDownload()
        if (!progress.onProgress(99, 100)) throw DownloadException(DownloadFailure.Cancelled)
        downloadFailure?.let { throw DownloadException(it) }
        downloaded += pack
        installed += pack
    }

    override fun remove(pack: String) {
        installed -= pack
    }

    override fun preload(languages: List<String>) = Unit

    override fun unload() = Unit

    override fun transcribe(samples: FloatArray, languages: List<String>, vocabulary: List<String>): Transcript {
        check(!recognitionFails) { "broken model" }
        heardLanguages = languages
        heardVocabulary = vocabulary
        return transcript
    }
}
