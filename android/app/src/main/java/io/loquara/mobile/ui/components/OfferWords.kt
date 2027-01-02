package io.loquara.mobile.ui.components

import android.content.Context
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.LocalContext
import io.loquara.mobile.R
import io.loquara.mobile.dictation.LanguageOffer
import io.loquara.mobile.dictation.OfferStep
import io.loquara.mobile.speech.DownloadFailure

/** What every surface says about an offer. */
data class OfferWords(val title: String, val body: String? = null)

@Composable
fun offerWords(offer: LanguageOffer): OfferWords = offerWords(LocalContext.current, offer)

fun offerWords(context: Context, offer: LanguageOffer): OfferWords = when (val step = offer.step) {
    OfferStep.Asking -> {
        val body = if (offer.downloadBytes > 0) {
            context.getString(R.string.foreign_download_body, offer.downloadMegabytes)
        } else {
            context.getString(R.string.foreign_correct_body)
        }
        val mobile = context.getString(R.string.foreign_mobile_data).takeIf { offer.isOnMobileData }
        OfferWords(
            context.getString(R.string.foreign_question, offer.languageName),
            listOfNotNull(body, mobile).joinToString(" ")
        )
    }

    is OfferStep.Downloading -> when (step.failure) {
        null -> OfferWords(
            context.getString(R.string.foreign_downloading, offer.languageName),
            step.percent?.let { context.getString(R.string.foreign_percent, "$it") }
                ?: context.getString(R.string.languages_waiting)
        )

        DownloadFailure.Network -> OfferWords(
            context.getString(R.string.foreign_offline),
            context.getString(R.string.foreign_offline_body)
        )

        else -> OfferWords(context.getString(step.failure.message))
    }

    OfferStep.Reading -> OfferWords(
        context.getString(R.string.foreign_reading),
        context.getString(R.string.foreign_added, offer.languageName)
    )

    OfferStep.Failed -> OfferWords(context.getString(R.string.foreign_failed))

    is OfferStep.Done -> OfferWords(
        context.getString(if (step.previous != null) R.string.foreign_done else R.string.foreign_done_new),
        context.getString(R.string.foreign_added, offer.languageName)
    )
}
