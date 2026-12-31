package io.loquara.mobile.speech

import java.util.Locale
import org.json.JSONArray
import org.json.JSONObject

/**
 * @property code what the core calls the language
 * @property tag BCP 47 tag, for its display name
 * @property pack the pack to download for it
 */
data class Language(val code: String, val tag: String, val pack: String) {
    fun displayName(locale: Locale = Locale.getDefault()): String =
        Locale.forLanguageTag(tag).getDisplayName(locale).replaceFirstChar { it.titlecase(locale) }

    /** The language's name in itself, e.g. "Deutsch". */
    fun nativeName(): String = displayName(Locale.forLanguageTag(tag))

    /** For tight places such as the keyboard, e.g. "DE". */
    fun shortName(): String = tag.substringBefore('-').uppercase(Locale.ROOT)
}

data class Pack(val key: String, val languages: List<String>, val downloadBytes: Long)

/** Everything that can be downloaded. */
class Catalogue(val languages: List<Language>, val packs: List<Pack>, val sharedDownloadBytes: Long) {
    private val byCode = languages.associateBy { it.code }
    private val byKey = packs.associateBy { it.key }

    fun language(code: String): Language? = byCode[code]

    fun isReady(code: String, installed: Set<String>): Boolean =
        installed.any { code in byKey[it]?.languages.orEmpty() }

    /** Packs to download before all of [codes] can be recognized. */
    fun missingPacks(codes: Collection<String>, installed: Set<String>): List<String> {
        val available = installed.toMutableSet()
        return codes.mapNotNull { code ->
            if (isReady(code, available)) return@mapNotNull null
            language(code)?.pack?.also { available += it }
        }
    }

    fun isUsed(pack: String, codes: Collection<String>): Boolean = byKey[pack]?.languages.orEmpty().any { it in codes }

    /** Installed packs that none of [codes] needs any more. */
    fun unusedPacks(codes: Collection<String>, installed: Set<String>): List<String> =
        installed.filterNot { isUsed(it, codes) }

    fun downloadBytes(packs: Collection<String>, installed: Set<String>): Long {
        if (packs.isEmpty()) return 0
        return packs.sumOf { byKey[it]?.downloadBytes ?: 0 } + if (installed.isEmpty()) sharedDownloadBytes else 0
    }

    /** The languages of the user's phone that can be dictated in, or English. */
    fun suggested(locales: List<Locale>): List<String> =
        locales.mapNotNull(::match).distinct().ifEmpty { listOfNotNull(byCode["en"]?.code) }

    private fun match(locale: Locale): String? {
        val candidates = languages.filter { Locale.forLanguageTag(it.tag).language == locale.language }
        if (candidates.size < 2) return candidates.firstOrNull()?.code
        // Same language in several scripts, e.g. Chinese: the region decides when no script is given.
        val script = locale.script.ifEmpty { if (locale.country in TRADITIONAL_CHINESE) "Hant" else "" }
        return (candidates.find { Locale.forLanguageTag(it.tag).script == script } ?: candidates.first()).code
    }

    companion object {
        private val TRADITIONAL_CHINESE = setOf("TW", "HK", "MO")

        fun parse(json: String): Catalogue {
            val root = JSONObject(json)
            return Catalogue(
                languages = root.getJSONArray("languages").objects().map {
                    Language(it.getString("code"), it.getString("tag"), it.getString("pack"))
                },
                packs = root.getJSONArray("packs").objects().map {
                    Pack(it.getString("key"), it.getJSONArray("languages").strings(), it.getLong("downloadBytes"))
                },
                sharedDownloadBytes = root.getLong("sharedDownloadBytes")
            )
        }

        private fun JSONArray.objects() = List(length()) { getJSONObject(it) }

        private fun JSONArray.strings() = List(length()) { getString(it) }
    }
}
