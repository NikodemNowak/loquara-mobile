package io.loquara.mobile.dictation

import io.loquara.mobile.speech.DownloadFailure
import io.loquara.mobile.speech.Language
import java.util.Locale

/** Where a dictation started, and therefore the single place where a language offer may appear. */
enum class OfferSurface { App, Keyboard, Notification }

sealed interface OfferStep {
    data object Asking : OfferStep

    data class Downloading(val percent: Int?, val failure: DownloadFailure? = null) : OfferStep

    data object Reading : OfferStep

    data class Done(val text: String, val noteId: Long) : OfferStep
}

/** A question about a language that was spoken but never chosen, through download and re-reading. */
data class LanguageOffer(
    val code: String,
    val languageName: String,
    val downloadBytes: Long,
    val surface: OfferSurface,
    val step: OfferStep = OfferStep.Asking
) {
    /** The download size as the button names it, never rounded down to nothing. */
    val downloadMegabytes: String get() = ((downloadBytes + 999_999) / 1_000_000).toString()
}

/** Work to do in the background after the dictation result has already been delivered. */
class ForeignCheck internal constructor(
    internal val number: Int,
    internal val recording: Recording,
    internal val noteId: Long?,
    internal val languages: List<String>,
    internal val surface: OfferSurface,
    internal val deletionsBefore: Int,
    internal val createdAt: Long
)

/** Polish writes language names with a small letter inside a sentence. */
fun offerLanguageName(language: Language, locale: Locale = Locale.getDefault()): String {
    val name = language.displayName(locale)
    return if (locale.language == "pl") name.replaceFirstChar { it.lowercase(locale) } else name
}
