package io.loquara.mobile

import io.loquara.mobile.speech.Catalogue
import io.loquara.mobile.speech.DownloadException
import io.loquara.mobile.speech.DownloadFailure
import io.loquara.mobile.speech.DownloadProgress
import io.loquara.mobile.speech.SpeechCore
import io.loquara.mobile.speech.SpeechStream
import io.loquara.mobile.speech.StreamUpdate
import io.loquara.mobile.speech.Transcript

val testCatalogue = Catalogue.parse(
    """{
        "languages": [
            {"code": "cs", "tag": "cs", "pack": "pl-cs-sk"},
            {"code": "de", "tag": "de", "pack": "fr-de"},
            {"code": "en", "tag": "en", "pack": "en"},
            {"code": "fr", "tag": "fr", "pack": "fr-de"},
            {"code": "pl", "tag": "pl", "pack": "pl-cs-sk"},
            {"code": "zh-Hans", "tag": "zh-Hans", "pack": "zh"},
            {"code": "zh-Hant", "tag": "zh-Hant", "pack": "zh"}
        ],
        "packs": [
            {"key": "en", "languages": ["en"], "downloadBytes": 32000000},
            {"key": "fr-de", "languages": ["fr", "de"], "downloadBytes": 32000000},
            {"key": "pl-cs-sk", "languages": ["pl", "cs", "sk"], "downloadBytes": 36000000},
            {"key": "zh", "languages": ["zh-Hans", "zh-Hant"], "downloadBytes": 41000000}
        ],
        "sharedDownloadBytes": 6000000
    }"""
)

class FakeSpeechCore(val installed: MutableSet<String> = mutableSetOf()) : SpeechCore {
    var downloadFailure: DownloadFailure? = null
    var duringDownload: () -> Unit = {}
    var transcript = Transcript("", "")
    var recognitionFails = false
    var duringRecognition: () -> Unit = {}
    var heardLanguages: List<String>? = null
    var heardVocabulary: List<String>? = null
    var foreignLanguage: String? = null
    var foreignLanguageFailure: String? = null
    var checkedForeignSamples = 0
    var checkedForeignLanguages: List<String>? = null
    var duringForeignCheck: () -> Unit = {}
    val downloaded = mutableListOf<String>()

    /** What the next pushes of sound bring. */
    val updates = ArrayDeque<StreamUpdate>()
    var openStreams = 0

    /** All that the streams were given. */
    @Volatile
    var heardSamples = 0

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

    override fun foreignLanguage(samples: FloatArray, languages: List<String>): String? {
        duringForeignCheck()
        checkedForeignSamples = samples.size
        checkedForeignLanguages = languages
        foreignLanguageFailure?.let { throw IllegalStateException(it) }
        return foreignLanguage
    }

    override fun openStream(languages: List<String>, vocabulary: List<String>): SpeechStream {
        openStreams++
        heardLanguages = languages
        heardVocabulary = vocabulary
        return object : SpeechStream {
            override fun push(samples: FloatArray): StreamUpdate {
                check(!recognitionFails) { "broken model" }
                heardSamples += samples.size
                return updates.removeFirstOrNull() ?: StreamUpdate(emptyList(), "", null)
            }

            override fun finish(): Transcript {
                duringRecognition()
                check(!recognitionFails) { "broken model" }
                return transcript
            }

            override fun close() {
                openStreams--
            }
        }
    }
}
