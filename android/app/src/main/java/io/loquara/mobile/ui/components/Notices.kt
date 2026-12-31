package io.loquara.mobile.ui.components

import android.content.Context
import android.content.Intent
import android.provider.Settings
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.core.net.toUri
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.dictation.DictationError
import io.loquara.mobile.ui.NoteActions
import io.loquara.mobile.ui.message
import io.loquara.mobile.ui.theme.Theme
import kotlinx.coroutines.delay

/** What just happened, above the bar: an error, a deleted note, a language on its way. */
@Composable
fun Notices(app: LoquaraApp, actions: NoteActions, error: DictationError?, onAddLanguage: () -> Unit) {
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    val packs by app.packs.state.collectAsStateWithLifecycle()
    val deleted = actions.deleted
    val download = settings.languages.firstNotNullOfOrNull { app.packs.downloadOf(it, packs) }
    when {
        error != null -> ErrorNotice(app, error, onAddLanguage)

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

        download != null -> Column(
            Modifier.fillMaxWidth().padding(horizontal = Theme.margin),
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
                app.dictation.dismissError()
                openAppSettings(context)
            }

            DictationError.NoLanguage -> TextAction(stringResource(R.string.languages_title)) {
                app.dictation.dismissError()
                onAddLanguage()
            }

            else -> Unit
        }
        IconAction(Icons.Rounded.Close, R.string.common_close, onClick = app.dictation::dismissError)
    }
}

@Composable
private fun Notice(text: String, actions: @Composable () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .padding(start = Theme.margin, end = Theme.margin - 14.dp)
            .heightIn(min = 48.dp)
            .semantics { liveRegion = LiveRegionMode.Polite },
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(text, Modifier.weight(1f).padding(end = 16.dp), style = Theme.caption)
        actions()
    }
}

fun openAppSettings(context: Context) = context.startActivity(
    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, "package:${context.packageName}".toUri())
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
)

private const val UNDO_MS = 6_000L
