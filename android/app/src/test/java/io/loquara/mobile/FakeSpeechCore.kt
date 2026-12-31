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
    var heardLanguages: List<String>? = null
    var heardVocabulary: List<String>? = null
    val downloaded = mutableListOf<String>()

    /** What the next pushes of sound bring. */
    val updates = ArrayDeque<StreamUpdate>()
    var openStreams = 0
    var finishedStreams = 0
    var transcribed = 0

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

    override fun openStream(languages: List<String>, vocabulary: List<String>): SpeechStream {
        openStreams++
        return object : SpeechStream {
            override fun push(samples: FloatArray): StreamUpdate {
                check(!recognitionFails) { "broken model" }
                return updates.removeFirstOrNull() ?: StreamUpdate(emptyList(), "", null)
            }

            override fun finish(): Transcript {
                check(!recognitionFails) { "broken model" }
                finishedStreams++
                return transcript
            }

            override fun close() {
                openStreams--
            }
        }
    }

    override fun transcribe(samples: FloatArray, languages: List<String>, vocabulary: List<String>): Transcript {
        check(!recognitionFails) { "broken model" }
        transcribed++
        heardLanguages = languages
        heardVocabulary = vocabulary
        return transcript
    }
}
