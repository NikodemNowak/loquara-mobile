package io.loquara.mobile.ui.components

import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.Settings
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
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
import io.loquara.mobile.ui.NoteActions
import io.loquara.mobile.ui.size
import io.loquara.mobile.ui.theme.Theme
import kotlinx.coroutines.delay

/** What just happened, above the bar: an error, something thrown away, a language on its way. */
@Composable
fun Notices(app: LoquaraApp, actions: NoteActions, state: DictationState, onAddLanguage: () -> Unit) {
    val context = LocalContext.current
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    val packs by app.packs.state.collectAsStateWithLifecycle()
    val deleted = actions.deleted
    val offer = state.offer?.takeIf { it.surface == OfferSurface.App }
    val download = settings.languages.firstNotNullOfOrNull { app.packs.downloadOf(it, packs) }
    when {
        // Goes by itself, the error does not.
        state.canRestore -> Notice(stringResource(R.string.record_discarded)) {
            TextAction(stringResource(R.string.record_restore), Modifier.padding(end = 14.dp)) {
                DictationService.restore(context)
            }
        }

        offer != null -> OfferNotice(app, offer, hasClipboardPreview = state.isCopied)

        state.error != null -> ErrorNotice(app, state.error, onAddLanguage)
        state.ending != null -> PassingNotice(app, stringResource(state.ending.message))

        deleted != null -> {
            LaunchedEffect(deleted) {
                delay(UNDO_MS)
                actions.forgetDeleted()
            }
            Notice(stringResource(R.string.notes_deleted)) {
                TextAction(
                    stringResource(R.string.common_undo),
                    Modifier.padding(end = 14.dp),
                    actions::restore
                )
            }
        }

        state.hasRescued -> PassingNotice(app, stringResource(R.string.record_rescued))

        state.isRescuing -> Notice(stringResource(R.string.record_rescuing)) {}

        download != null -> Column(
            Modifier.fillMaxWidth().padding(horizontal = Theme.margin).padding(bottom = 16.dp),
            Arrangement.spacedBy(8.dp)
        ) {
            Text(stringResource(R.string.languages_preparing), style = Theme.caption)
            DownloadStatus(download, app.packs::downloadMissing)
        }
    }
}

@Composable
private fun ErrorNotice(app: LoquaraApp, error: DictationError, onAddLanguage: () -> Unit) {
    val context = LocalContext.current
    Notice(stringResource(error.message)) {
        when (error) {
            DictationError.MicrophoneDenied -> TextAction(stringResource(R.string.common_open_settings)) {
                app.dictation.dismiss()
                openAppSettings(context)
            }

            DictationError.NoLanguage -> TextAction(stringResource(R.string.languages_title)) {
                app.dictation.dismiss()
                onAddLanguage()
            }

            else -> Unit
        }
        IconAction(Icons.Rounded.Close, R.string.common_close, onClick = app.dictation::dismiss)
    }
}

/** Stays until the user has seen it. */
@Composable
private fun PassingNotice(app: LoquaraApp, text: String) = Notice(text) {
    IconAction(Icons.Rounded.Close, R.string.common_close, onClick = app.dictation::dismiss)
}

@Composable
private fun Notice(text: String, actions: @Composable () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            // A long one stands above the soft edge of the page, which hides the words only further down.
            .bottomFade(28.dp, below = 48.dp)
            .padding(start = Theme.margin, top = 28.dp, end = Theme.margin - 14.dp, bottom = 16.dp)
            .heightIn(min = 48.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Announcement(text)
        Text(text, Modifier.weight(1f).padding(end = 16.dp), style = Theme.caption)
        actions()
    }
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

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun OfferNotice(app: LoquaraApp, offer: LanguageOffer, hasClipboardPreview: Boolean) {
    val context = LocalContext.current
    // Keep the offer clear of Android 13+'s bottom-left clipboard preview without moving it under a finger later.
    val extraBottom = remember(offer.code) {
        if (hasClipboardPreview && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) 64.dp else 12.dp
    }
    LaunchedEffect(offer.code, offer.step) {
        if (offer.step is OfferStep.Asking || offer.step is OfferStep.Done) {
            delay(OFFER_MS)
            app.dictation.endOffer()
        }
    }
    when (val step = offer.step) {
        OfferStep.Asking -> {
            val heard = stringResource(R.string.offer_heard, offer.languageName)
            val addLabel = if (offer.downloadBytes > 0) {
                stringResource(R.string.offer_add_size, size(context, offer.downloadBytes))
            } else {
                stringResource(R.string.offer_add)
            }
            val look = Theme.look
            Column(
                Modifier
                    .fillMaxWidth()
                    .bottomFade(28.dp, below = 48.dp + extraBottom)
                    .padding(start = Theme.margin, top = 28.dp, end = Theme.margin, bottom = extraBottom),
                Arrangement.spacedBy(10.dp)
            ) {
                Announcement(heard)
                Text(heard, style = Theme.caption)
                FlowRow(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(20.dp, Alignment.End),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    TextAction(stringResource(R.string.offer_not_now), onClick = app.dictation::declineOffer)
                    Box(
                        Modifier
                            .pressable(onClick = app.dictation::acceptOffer)
                            .clip(CircleShape)
                            .background(look.text)
                            .heightIn(min = 48.dp)
                            .padding(horizontal = 20.dp, vertical = 8.dp),
                        Alignment.Center
                    ) { Text(addLabel, style = Theme.label, color = look.background, maxLines = 1) }
                }
            }
        }

        is OfferStep.Downloading -> {
            val look = Theme.look
            Column(
                Modifier
                    .fillMaxWidth()
                    .bottomFade(28.dp, below = 48.dp + extraBottom)
                    .padding(start = Theme.margin, top = 28.dp, end = Theme.margin, bottom = extraBottom),
                Arrangement.spacedBy(6.dp)
            ) {
                val failure = step.failure
                if (failure != null) {
                    val text = stringResource(failure.message)
                    Announcement(text)
                    Text(text, style = Theme.caption)
                    FlowRow(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(20.dp, Alignment.End)
                    ) {
                        TextAction(stringResource(R.string.common_cancel), onClick = app.dictation::declineOffer)
                        TextAction(stringResource(R.string.common_try_again), onClick = app.dictation::retryOffer)
                    }
                } else {
                    val status = step.percent?.let { stringResource(R.string.languages_downloading, "$it") }
                        ?: stringResource(R.string.languages_waiting)
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Text(status, Modifier.weight(1f).padding(end = 16.dp), style = Theme.caption)
                        TextAction(stringResource(R.string.common_cancel), onClick = app.dictation::declineOffer)
                    }
                    val fraction = (step.percent ?: 0) / 100f
                    Box(Modifier.fillMaxWidth().height(1.5.dp).background(look.line)) {
                        Box(Modifier.fillMaxWidth(fraction).height(1.5.dp).background(look.text))
                    }
                }
            }
        }

        OfferStep.Reading -> Notice(stringResource(R.string.offer_reading)) {}

        is OfferStep.Done -> {
            val title = stringResource(R.string.offer_done)
            Row(
                Modifier
                    .fillMaxWidth()
                    .bottomFade(28.dp, below = 48.dp)
                    .padding(start = Theme.margin, top = 28.dp, end = Theme.margin - 14.dp, bottom = 16.dp)
                    .heightIn(min = 48.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Announcement(title)
                Column(Modifier.weight(1f).padding(end = 16.dp), Arrangement.spacedBy(2.dp)) {
                    Text(title, style = Theme.caption)
                    Text(
                        step.text,
                        style = Theme.caption,
                        color = Theme.look.secondaryText,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis
                    )
                }
                TextAction(
                    stringResource(R.string.common_copy),
                    Modifier.padding(end = 6.dp),
                    onClick = app.dictation::copyOffer
                )
                IconAction(Icons.Rounded.Close, R.string.common_close, onClick = app.dictation::endOffer)
            }
        }
    }
}

private const val UNDO_MS = 6_000L
private const val OFFER_MS = 15_000L
