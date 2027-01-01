package io.loquara.mobile.ui.screens

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.notes.Note
import io.loquara.mobile.notes.VoiceTrace
import io.loquara.mobile.ui.Navigator
import io.loquara.mobile.ui.NoteActions
import io.loquara.mobile.ui.components.BackBar
import io.loquara.mobile.ui.components.Caption
import io.loquara.mobile.ui.components.TextAction
import io.loquara.mobile.ui.dayAndTime
import io.loquara.mobile.ui.duration
import io.loquara.mobile.ui.theme.Theme
import kotlinx.coroutines.delay

/** The note itself is the text field: tap anywhere in it to edit. */
@Composable
fun NoteScreen(app: LoquaraApp, id: Long, navigator: Navigator, actions: NoteActions) {
    val notes by app.notes.notes.collectAsStateWithLifecycle()
    // Not yet when Android closed the app meanwhile and opens it again with this screen.
    val isLoaded = notes != null
    // Kept as it was when opened, so the screen does not go blank while it closes after deleting.
    val note = remember(id, isLoaded) { notes?.find { it.id == id } }
    if (note == null) {
        if (isLoaded) LaunchedEffect(Unit) { navigator.back() }
        return
    }
    val focus = LocalFocusManager.current
    // Every change is saved at once, so there is nothing else to keep. Android would refuse to keep hours of text.
    var text by remember(id) { mutableStateOf(note.text) }
    var isEditing by remember { mutableStateOf(false) }
    val change = { edited: String ->
        text = edited
        // An emptied note keeps its last text; deleting has its own button.
        if (edited.isNotBlank()) app.notes.setText(id, edited.trim())
    }

    Column(
        Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        BackBar(navigator::back) {
            if (isEditing) {
                TextAction(stringResource(R.string.record_finish)) {
                    isEditing = false
                    focus.clearFocus()
                }
            }
        }
        Column(Modifier.widthIn(max = Theme.readableWidth).padding(horizontal = Theme.margin)) {
            Row(
                Modifier.fillMaxWidth().padding(top = 8.dp, bottom = 20.dp),
                Arrangement.spacedBy(16.dp),
                Alignment.CenterVertically
            ) {
                Caption(details(app, note), Modifier.weight(1f))
                VoiceTraceView(note.trace)
            }
            val label = stringResource(R.string.notes_text)
            val room = Modifier.weight(1f).fillMaxWidth()
            if (note.text.length > LONG_TEXT) {
                LongTextField(note.text, label, isEditing, change, { isEditing = it }, room)
            } else {
                BasicTextField(
                    text,
                    change,
                    room
                        .verticalScroll(rememberScrollState())
                        .onFocusChanged { isEditing = it.isFocused }
                        .semantics { contentDescription = label },
                    textStyle = Theme.editor.copy(color = Theme.look.text),
                    cursorBrush = SolidColor(Theme.look.text),
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences)
                )
            }
            if (!isEditing) {
                Actions(actions, note.copy(text = text.trim().ifEmpty { note.text }), navigator::back)
            }
        }
    }
}

@Composable
private fun Actions(actions: NoteActions, note: Note, onDeleted: () -> Unit) {
    var isCopied by remember { mutableStateOf(false) }
    LaunchedEffect(isCopied) {
        delay(COPIED_MS)
        isCopied = false
    }
    Row(Modifier.fillMaxWidth().padding(vertical = 12.dp), Arrangement.SpaceBetween) {
        TextAction(stringResource(if (isCopied) R.string.notes_copied else R.string.common_copy)) {
            isCopied = actions.copy(note)
        }
        TextAction(stringResource(R.string.common_share)) { actions.share(note) }
        TextAction(stringResource(R.string.common_delete)) {
            actions.delete(note)
            onDeleted()
        }
    }
}

/** When, how long and in which language. */
@Composable
private fun details(app: LoquaraApp, note: Note): String = listOfNotNull(
    dayAndTime(LocalContext.current, note.createdAt),
    if (note.durationMs > 0) duration(note.durationMs) else null,
    app.packs.catalogue.language(note.language)?.displayName()
).joinToString("   ")

/** How the voice went, as a quiet row of strokes. */
@Composable
private fun VoiceTraceView(trace: VoiceTrace) {
    if (trace.bars.isEmpty()) return
    val color = Theme.look.secondaryText
    Canvas(Modifier.size(96.dp, 24.dp)) {
        val step = size.width / trace.bars.size
        trace.bars.forEachIndexed { index, bar ->
            val height = maxOf(2.dp.toPx(), size.height * bar / 100)
            drawRoundRect(
                color,
                Offset(index * step, (size.height - height) / 2),
                Size(step * 0.45f, height),
                CornerRadius(step)
            )
        }
    }
}

private const val COPIED_MS = 2_000L

/** About ten minutes of speech. */
private const val LONG_TEXT = 8_000
