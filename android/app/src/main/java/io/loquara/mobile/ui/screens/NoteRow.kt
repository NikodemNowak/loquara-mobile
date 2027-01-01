package io.loquara.mobile.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxDefaults
import androidx.compose.material3.SwipeToDismissBoxState
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.loquara.mobile.R
import io.loquara.mobile.notes.Note
import io.loquara.mobile.ui.NoteActions
import io.loquara.mobile.ui.components.Caption
import io.loquara.mobile.ui.components.pressable
import io.loquara.mobile.ui.theme.Theme
import io.loquara.mobile.ui.whenMade
import kotlin.math.abs

/** A note that opens with a tap and slides aside to be deleted. */
@Composable
fun NoteRow(note: Note, actions: NoteActions, modifier: Modifier = Modifier, onOpen: () -> Unit) {
    val density = LocalDensity.current
    val threshold = SwipeToDismissBoxDefaults.positionalThreshold
    // Not saved: a note that is restored must stand in its place again.
    val swipe = remember(note.id) {
        SwipeToDismissBoxState(SwipeToDismissBoxValue.Settled, density, positionalThreshold = threshold)
    }
    LaunchedEffect(swipe.currentValue) {
        if (swipe.currentValue == SwipeToDismissBoxValue.EndToStart) actions.delete(note)
    }
    SwipeToDismissBox(
        swipe,
        backgroundContent = { DeleteSign(swipe) },
        modifier = modifier,
        enableDismissFromStartToEnd = false
    ) {
        NoteMenu(note, actions, onOpen) {
            Column(Modifier.fillMaxWidth().padding(vertical = 16.dp), Arrangement.spacedBy(6.dp)) {
                // Three rows need no more of it, and hours of text take long to lay out.
                Text(note.text.take(MOST_SHOWN), style = Theme.note, maxLines = 3, overflow = TextOverflow.Ellipsis)
                Caption(whenMade(LocalContext.current, note.createdAt))
            }
        }
    }
}

private const val MOST_SHOWN = 400

/** Comes with the finger. */
@Composable
private fun DeleteSign(swipe: SwipeToDismissBoxState) {
    Box(
        Modifier.fillMaxSize().graphicsLayer {
            val moved = runCatching { abs(swipe.requireOffset()) }.getOrDefault(0f)
            alpha = ((moved - 40.dp.toPx()) / 52.dp.toPx()).coerceIn(0f, 1f)
        },
        Alignment.CenterEnd
    ) {
        Box(Modifier.size(52.dp).background(Theme.look.text, CircleShape), Alignment.Center) {
            Icon(Icons.Rounded.DeleteOutline, null, tint = Theme.look.background)
        }
    }
}

/**
 * Opens with a tap; a long press shows what else can be done with the note.
 *
 * @param note null while there is none, and then nothing happens
 */
@Composable
fun NoteMenu(note: Note?, actions: NoteActions, onClick: () -> Unit, content: @Composable () -> Unit) {
    var isOpen by remember { mutableStateOf(false) }
    val delete = stringResource(R.string.common_delete)
    val touch = if (note == null) {
        Modifier
    } else {
        Modifier.pressable(onLongClick = { isOpen = true }, onClick = onClick).semantics {
            customActions = listOf(
                CustomAccessibilityAction(delete) {
                    actions.delete(note)
                    true
                }
            )
        }
    }
    Box(touch) {
        content()
        DropdownMenu(isOpen && note != null, { isOpen = false }) {
            val choose = { action: (Note) -> Unit ->
                isOpen = false
                note?.let(action)
                Unit
            }
            MenuItem(Icons.Rounded.ContentCopy, stringResource(R.string.common_copy)) { choose { actions.copy(it) } }
            MenuItem(Icons.Rounded.Share, stringResource(R.string.common_share)) { choose(actions::share) }
            MenuItem(Icons.Rounded.DeleteOutline, delete) { choose(actions::delete) }
        }
    }
}

@Composable
private fun MenuItem(icon: ImageVector, text: String, onClick: () -> Unit) =
    DropdownMenuItem({ Text(text, style = Theme.body) }, onClick, leadingIcon = { Icon(icon, null) })
