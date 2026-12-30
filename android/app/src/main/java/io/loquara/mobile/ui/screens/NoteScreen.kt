package io.loquara.mobile.ui.screens

import android.content.Context
import android.content.Intent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.ui.Navigator
import io.loquara.mobile.ui.components.IconAction
import io.loquara.mobile.ui.components.LocalMessages
import io.loquara.mobile.ui.components.TopBar
import io.loquara.mobile.ui.components.TraceView
import io.loquara.mobile.ui.describe
import io.loquara.mobile.ui.duration
import io.loquara.mobile.ui.timeOfDay
import java.time.Instant
import java.time.ZoneId

/** The note itself is the text field: tap anywhere in it to edit. */
@Composable
fun NoteScreen(app: LoquaraApp, id: Long, navigator: Navigator) {
    val context = LocalContext.current
    val messages = LocalMessages.current
    // Kept as it was when opened, so the screen does not go blank while it closes after deleting.
    val note = remember(id) { app.notes.notes.value?.find { it.id == id } }
    if (note == null) {
        LaunchedEffect(Unit) { navigator.back() }
        return
    }
    var text by rememberSaveable(id) { mutableStateOf(note.text) }
    val latest by rememberUpdatedState(text)
    val copied = stringResource(R.string.notes_copied)
    val deleted = stringResource(R.string.notes_deleted)
    val undo = stringResource(R.string.common_undo)

    DisposableEffect(id) {
        onDispose { if (latest.isNotBlank() && latest != note.text) app.notes.setText(id, latest.trim()) }
    }

    Column(Modifier.imePadding()) {
        TopBar(onBack = navigator::back) {
            IconAction(Icons.Rounded.ContentCopy, R.string.common_copy) {
                app.copy(text)
                messages.show(copied)
            }
            IconAction(Icons.Rounded.Share, R.string.common_share) { share(context, text) }
            IconAction(Icons.Rounded.DeleteOutline, R.string.common_delete) {
                val removed = note.copy(text = text.ifBlank { note.text })
                app.dictation.pending.forget(id)
                app.notes.delete(id)
                navigator.back()
                messages.show(deleted, undo) { app.notes.restore(removed) }
            }
        }
        Column(
            Modifier.fillMaxWidth().weight(1f).verticalScroll(rememberScrollState()).padding(24.dp),
            verticalArrangement = Arrangement.spacedBy(20.dp)
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                TraceView(note.trace, active = true, large = true)
                Text(duration(note.durationMs), color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            val day = Instant.ofEpochMilli(note.createdAt).atZone(ZoneId.systemDefault()).toLocalDate()
            val language = app.packs.catalogue.language(note.language)?.displayName()
            Text(
                listOfNotNull(day.describe(context), timeOfDay(context, note.createdAt), language).joinToString(),
                style = MaterialTheme.typography.labelLarge,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            BasicTextField(
                text,
                onValueChange = { text = it },
                Modifier.fillMaxWidth(),
                textStyle = MaterialTheme.typography.headlineSmall.copy(color = MaterialTheme.colorScheme.onBackground),
                cursorBrush = SolidColor(MaterialTheme.colorScheme.primary)
            )
        }
    }
}

private fun share(context: Context, text: String) {
    val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text)
    context.startActivity(Intent.createChooser(send, null))
}
