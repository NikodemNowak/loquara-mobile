package io.loquara.mobile.dictation

import io.loquara.mobile.notes.Note
import io.loquara.mobile.speech.DownloadFailure
import io.loquara.mobile.speech.Language
import java.util.Locale

/** Where a dictation started, and therefore the single place where a language offer may appear. */
enum class OfferSurface { App, Keyboard, Notification }

sealed interface OfferStep {
    data object Asking : OfferStep

    /** @property percent null while it waits; with a [failure], how far it had come */
    data class Downloading(val percent: Int?, val failure: DownloadFailure? = null) : OfferStep

    data object Reading : OfferStep

    /** The recording could not be read again. */
    data object Failed : OfferStep

    /**
     * @property noteId the note with the new [text]
     * @property previous that note as it was, null when the [text] is a new note
     * @property original what was first written down and inserted, null if nothing was recognized
     */
    data class Done(val text: String, val noteId: Long, val previous: Note? = null, val original: String? = null) :
        OfferStep
}

/** A question about a language that was spoken but never chosen, through download and re-reading. */
data class LanguageOffer(
    val code: String,
    val languageName: String,
    val downloadBytes: Long,
    val surface: OfferSurface,
    val step: OfferStep = OfferStep.Asking,
    val isOnMobileData: Boolean = false
) {
    /** The download size as the button names it, never rounded down to nothing. */
    val downloadMegabytes: String get() = ((downloadBytes + 999_999) / 1_000_000).toString()

    /** [languageName] where it stands alone. */
    val title: String get() = languageName.replaceFirstChar { it.uppercase() }
}

/** Work to do in the background after the dictation result has already been delivered. */
class ForeignCheck internal constructor(
    internal val number: Int,
    internal val recording: Recording,
    internal val noteId: Long?,
    internal val languages: List<String>,
    internal val surface: OfferSurface,
    internal val deletionsBefore: Int,
    internal val createdAt: Long,
    /** The text that was written down, null if nothing was recognized. */
    internal val original: String?
)

/** Polish writes language names with a small letter inside a sentence. */
fun offerLanguageName(language: Language, locale: Locale = Locale.getDefault()): String {
    val name = language.displayName(locale)
    return if (locale.language == "pl") name.replaceFirstChar { it.lowercase(locale) } else name
}
