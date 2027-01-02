package io.loquara.mobile.ui.components

import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.Settings
import androidx.annotation.StringRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.core.net.toUri
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.dictation.DictationError
import io.loquara.mobile.dictation.DictationService
import io.loquara.mobile.dictation.DictationState
import io.loquara.mobile.dictation.LanguageOffer
import io.loquara.mobile.dictation.OfferStep
import io.loquara.mobile.dictation.OfferSurface
import io.loquara.mobile.notes.Note
import io.loquara.mobile.speech.Download
import io.loquara.mobile.speech.DownloadFailure
import io.loquara.mobile.ui.NoteActions
import io.loquara.mobile.ui.light.Globe
import io.loquara.mobile.ui.theme.Theme
import kotlinx.coroutines.delay

/** What the place above the bar can say, one thing at a time. */
private sealed interface Notice {
    data object Restore : Notice

    data class Offer(val offer: LanguageOffer) : Notice

    data class Error(val error: DictationError) : Notice

    data class Passing(@StringRes val text: Int) : Notice

    data class Deleted(val note: Note) : Notice

    data object Rescuing : Notice

    data class Downloading(val download: Download) : Notice
}

/** What just happened, above the bar: an error, something thrown away, a language on its way. */
@Composable
fun Notices(app: LoquaraApp, actions: NoteActions, state: DictationState, onAddLanguage: () -> Unit) {
    val context = LocalContext.current
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    val packs by app.packs.state.collectAsStateWithLifecycle()
    val deleted = actions.deleted
    val offer = state.offer?.takeIf { it.surface == OfferSurface.App }
    // A question and an outcome come before passing words, a job that runs by itself comes after them.
    val isWaitingForUser = offer?.step.let { it == OfferStep.Asking || it == OfferStep.Failed || it is OfferStep.Done }
    // Keep buttons clear of Android 13+'s clipboard preview without moving them under a finger later.
    val bottom = if (state.isCopied && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) 64.dp else 12.dp
    val download = settings.languages.firstNotNullOfOrNull { app.packs.downloadOf(it, packs) }
    val notice = when {
        // Goes by itself, the error does not.
        state.canRestore -> Notice.Restore

        offer != null && isWaitingForUser -> Notice.Offer(offer)

        state.error != null -> Notice.Error(state.error)

        state.ending != null -> Notice.Passing(state.ending.message)

        deleted != null -> Notice.Deleted(deleted)

        state.hasRescued -> Notice.Passing(R.string.record_rescued)

        state.isRescuing -> Notice.Rescuing

        offer != null -> Notice.Offer(offer)

        download != null -> Notice.Downloading(download)

        else -> null
    }
    // Only what is new comes in anew, not a percent that moved.
    val kind = { it: Notice -> if (it is Notice.Offer) it.offer.step::class else it::class }
    CardSlot(notice, kind = kind) { shown ->
        when (shown) {
            Notice.Restore -> CompactCard(stringResource(R.string.record_discarded), bottom) {
                CardButton(stringResource(R.string.record_restore), height = 40.dp) {
                    DictationService.restore(context)
                }
            }

            is Notice.Offer -> OfferCard(app, shown.offer, bottom)

            is Notice.Error -> ErrorNotice(app, shown.error, onAddLanguage)

            is Notice.Passing -> PassingNotice(app, stringResource(shown.text))

            is Notice.Deleted -> {
                val millis = rememberUndoMillis()
                LaunchedEffect(shown.note) {
                    delay(millis)
                    actions.forgetDeleted()
                }
                CompactCard(stringResource(R.string.notes_deleted), bottom) {
                    CardButton(stringResource(R.string.common_undo), height = 40.dp, onClick = actions::restore)
                }
            }

            Notice.Rescuing -> CompactCard(stringResource(R.string.record_rescuing), bottom) {}

            is Notice.Downloading -> MessageCard(bottom = bottom) {
                Column(Modifier.padding(horizontal = 20.dp, vertical = 16.dp), Arrangement.spacedBy(8.dp)) {
                    Text(stringResource(R.string.languages_preparing), style = Theme.label)
                    DownloadStatus(shown.download, app.packs::downloadMissing)
                }
            }
        }
    }
}

@Composable
private fun ErrorNotice(app: LoquaraApp, error: DictationError, onAddLanguage: () -> Unit) {
    val context = LocalContext.current
    CompactCard(stringResource(error.message)) {
        when (error) {
            DictationError.MicrophoneDenied -> CardButton(
                stringResource(R.string.common_open_settings),
                height = 40.dp
            ) {
                app.dictation.dismiss()
                openAppSettings(context)
            }

            DictationError.NoLanguage -> CardButton(stringResource(R.string.languages_title), height = 40.dp) {
                app.dictation.dismiss()
                onAddLanguage()
            }

            else -> Unit
        }
        IconAction(Glyphs.Close, R.string.common_close, onClick = app.dictation::dismiss)
    }
}

/** Stays until the user has seen it. */
@Composable
private fun PassingNotice(app: LoquaraApp, text: String) = CompactCard(text) {
    IconAction(Glyphs.Close, R.string.common_close, onClick = app.dictation::dismiss)
}

/** Tells a screen reader about something new, where a live region would only tell about changes. */
@Composable
fun Announcement(text: String) {
    val view = LocalView.current
    @Suppress("DEPRECATION")
    LaunchedEffect(text) { view.announceForAccessibility(text) }
}

fun openAppSettings(context: Context) = context.startActivity(
    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, "package:${context.packageName}".toUri())
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
)

/** The question about a language, its download, and what came of it. */
@Composable
private fun OfferCard(app: LoquaraApp, offer: LanguageOffer, bottom: Dp) {
    val words = offerWords(offer)
    val step = offer.step
    MessageCard(bottom = bottom) {
        Box {
            Column(Modifier.padding(start = 14.dp, top = 18.dp, end = 14.dp, bottom = 14.dp)) {
                // Only a change of state is said aloud, not every percent.
                Announcement(words.title)
                Row(
                    horizontalArrangement = Arrangement.spacedBy(16.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    if (LocalConfiguration.current.screenWidthDp >= NARROW || LocalDensity.current.fontScale < 1.5f) {
                        OfferGlobe(offer)
                    }
                    Column(Modifier.weight(1f), Arrangement.spacedBy(4.dp)) {
                        // Room for the closing cross in the corner.
                        val end = if (step is OfferStep.Done) 32.dp else 0.dp
                        Text(words.title, Modifier.padding(end = end), style = Theme.headline)
                        words.body?.let { Text(it, style = Theme.caption, color = Theme.look.cardText) }
                    }
                }
                OfferButtons(app, step)
            }
            if (step is OfferStep.Done) {
                IconAction(
                    Glyphs.Close,
                    R.string.common_close,
                    Modifier.align(Alignment.TopEnd).padding(top = 4.dp, end = 4.dp),
                    onClick = app.dictation::endOffer
                )
            }
        }
    }
}

@Composable
private fun OfferGlobe(offer: LanguageOffer) {
    val step = offer.step
    Globe(
        60.dp,
        progress = (step as? OfferStep.Downloading)?.let { (it.percent ?: 0) / 100f },
        isColourless = (step as? OfferStep.Downloading)?.failure != null,
        isGreeting = step == OfferStep.Asking,
        isReading = step == OfferStep.Reading
    )
}

@Composable
private fun OfferButtons(app: LoquaraApp, step: OfferStep) {
    val dictation = app.dictation
    val cancel: @Composable (Modifier) -> Unit = {
        CardButton(stringResource(R.string.common_cancel), it, onClick = dictation::declineOffer)
    }
    val tryAgain: @Composable (Modifier) -> Unit = {
        CardButton(stringResource(R.string.common_try_again), it, isMain = true, onClick = dictation::retryOffer)
    }
    when (step) {
        OfferStep.Asking -> CardButtons(
            { CardButton(stringResource(R.string.foreign_no), it, onClick = dictation::declineOffer) },
            { CardButton(stringResource(R.string.foreign_yes), it, isMain = true, onClick = dictation::acceptOffer) }
        )

        is OfferStep.Downloading -> CardButtons(
            cancel,
            // Without a connection it goes on by itself.
            tryAgain.takeIf { step.failure != null && step.failure != DownloadFailure.Network }
        )

        OfferStep.Reading -> Unit

        OfferStep.Failed -> CardButtons(cancel, tryAgain)

        is OfferStep.Done -> CardButtons(
            { CardButton(stringResource(R.string.common_undo), it, onClick = dictation::undoOffer) },
            { CardButton(stringResource(R.string.common_copy), it, isMain = true, onClick = dictation::copyOffer) }
        )
    }
}

private const val NARROW = 340
