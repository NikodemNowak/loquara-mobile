package io.loquara.mobile.ui.screens

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.dictation.DictationError
import io.loquara.mobile.notes.Note
import io.loquara.mobile.notes.byDay
import io.loquara.mobile.ui.Navigator
import io.loquara.mobile.ui.Screen
import io.loquara.mobile.ui.components.IconAction
import io.loquara.mobile.ui.components.LanguageSwitch
import io.loquara.mobile.ui.components.Message
import io.loquara.mobile.ui.components.RecordControl
import io.loquara.mobile.ui.components.SearchField
import io.loquara.mobile.ui.components.TraceView
import io.loquara.mobile.ui.components.openAppSettings
import io.loquara.mobile.ui.describe
import io.loquara.mobile.ui.message
import io.loquara.mobile.ui.timeOfDay

@Composable
fun NotesScreen(app: LoquaraApp, navigator: Navigator, onDictate: () -> Unit) {
    val context = LocalContext.current
    val notes by app.notes.notes.collectAsStateWithLifecycle()
    val dictation by app.dictation.state.collectAsStateWithLifecycle()
    var searching by rememberSaveable { mutableStateOf(false) }
    var query by rememberSaveable { mutableStateOf("") }
    val days = remember(notes, query) { notes.orEmpty().byDay(query) }
    val newest = dictation.lastNote
    val list = rememberLazyListState()

    LaunchedEffect(newest?.id) {
        if (newest != null) {
            searching = false
            query = ""
            list.animateScrollToItem(0)
        }
    }

    Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing)) {
        Row(
            Modifier.fillMaxWidth().padding(start = 24.dp, end = 12.dp, top = 12.dp, bottom = 4.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            if (searching) {
                SearchField(
                    query,
                    onChange = { query = it },
                    hint = stringResource(R.string.notes_search),
                    onClose = {
                        searching = false
                        query = ""
                    },
                    modifier = Modifier.weight(1f)
                )
            } else {
                Text(
                    stringResource(R.string.notes_title),
                    Modifier.weight(1f).semantics { heading() },
                    style = MaterialTheme.typography.headlineMedium
                )
                if (!notes.isNullOrEmpty()) {
                    IconAction(Icons.Rounded.Search, R.string.notes_search) { searching = true }
                }
                IconAction(Icons.Rounded.Tune, R.string.settings_title) { navigator.open(Screen.Settings) }
            }
        }

        Box(Modifier.weight(1f)) {
            when {
                notes == null -> Unit

                notes!!.isEmpty() -> EmptyNotes()

                days.isEmpty() -> Text(
                    stringResource(R.string.notes_no_results, query.trim()),
                    Modifier.padding(24.dp),
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )

                else -> LazyColumn(state = list, contentPadding = PaddingValues(bottom = 24.dp)) {
                    days.forEach { day ->
                        item(key = day.date.toString()) {
                            Text(
                                day.date.describe(context),
                                Modifier
                                    .animateItem()
                                    .padding(start = 24.dp, end = 24.dp, top = 24.dp, bottom = 4.dp)
                                    .semantics { heading() },
                                style = MaterialTheme.typography.labelLarge,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                        items(day.notes, key = { it.id }) { note ->
                            NoteRow(
                                note,
                                isNew = note.id == newest?.id,
                                modifier = Modifier.animateItem(),
                                onClick = { navigator.open(Screen.Note, note.id) }
                            )
                        }
                    }
                }
            }
        }

        dictation.error?.let { error ->
            val denied = error == DictationError.MicrophoneDenied
            val noLanguage = error == DictationError.NoLanguage
            Message(
                stringResource(error.message),
                action = when {
                    denied -> stringResource(R.string.common_open_settings)
                    noLanguage -> stringResource(R.string.languages_add)
                    else -> null
                },
                onAction = {
                    app.dictation.dismissError()
                    if (denied) openAppSettings(context) else navigator.open(Screen.AddLanguage)
                },
                onDismiss = app.dictation::dismissError
            )
        }
        Dock(app, navigator, onDictate)
    }
}

@Composable
private fun EmptyNotes() {
    Column(
        Modifier.fillMaxSize().padding(horizontal = 24.dp, vertical = 32.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.Bottom)
    ) {
        Text(stringResource(R.string.notes_empty_title), style = MaterialTheme.typography.headlineSmall)
        Text(
            stringResource(R.string.notes_empty_body),
            style = MaterialTheme.typography.bodyLarge,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
    }
}

@Composable
private fun NoteRow(note: Note, isNew: Boolean, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val context = LocalContext.current
    Column(
        modifier.fillMaxWidth().clickable(onClick = onClick).padding(horizontal = 24.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            TraceView(note.trace, active = isNew)
            Text(
                timeOfDay(context, note.createdAt),
                style = MaterialTheme.typography.labelMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
        Text(
            note.text,
            style = if (isNew) MaterialTheme.typography.headlineSmall else MaterialTheme.typography.bodyLarge,
            maxLines = if (isNew) 8 else 3,
            overflow = TextOverflow.Ellipsis
        )
    }
}

@Composable
private fun Dock(app: LoquaraApp, navigator: Navigator, onDictate: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().navigationBarsPadding().padding(horizontal = 20.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        LanguageSwitch(app, Modifier.weight(1f), onManage = { navigator.open(Screen.Languages) })
        // Not in the middle: after a note is copied, Android shows its clipboard preview there.
        RecordControl(stringResource(R.string.record_start), onDictate)
    }
}
