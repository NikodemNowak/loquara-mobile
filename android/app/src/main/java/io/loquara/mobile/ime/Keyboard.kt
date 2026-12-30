package io.loquara.mobile.ime

import android.view.KeyEvent
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Backspace
import androidx.compose.material.icons.automirrored.rounded.KeyboardReturn
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.ContentPaste
import androidx.compose.material.icons.rounded.Keyboard
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.dictation.DictationService
import io.loquara.mobile.dictation.Phase
import io.loquara.mobile.ui.components.LiveVoice
import io.loquara.mobile.ui.components.RecordControl
import io.loquara.mobile.ui.languageLabel
import io.loquara.mobile.ui.message
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

class KeyboardActions(
    val onDictate: () -> Unit,
    val onInsert: (String) -> Unit,
    val onKey: (Int) -> Unit,
    val onEnter: () -> Unit,
    val onSwitchKeyboard: () -> Unit
)

@Composable
fun Keyboard(app: LoquaraApp, actions: KeyboardActions) {
    val context = LocalContext.current
    val dictation by app.dictation.state.collectAsStateWithLifecycle()
    val levels by app.dictation.levels.collectAsStateWithLifecycle()
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    val notes by app.notes.notes.collectAsStateWithLifecycle()
    val lastNote = notes?.firstOrNull()

    Column(
        Modifier
            .fillMaxWidth()
            .background(MaterialTheme.colorScheme.background)
            .navigationBarsPadding()
            .padding(horizontal = 8.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Row(Modifier.fillMaxWidth().height(40.dp), verticalAlignment = Alignment.CenterVertically) {
            TextButton(
                onClick = { app.settings.update { it.withNextLanguage() } },
                enabled = settings.languages.size > 1 && dictation.phase == Phase.Idle
            ) { Text(settings.languageLabel(context, app.packs.catalogue)) }
            val status = when (dictation.phase) {
                Phase.Recording -> stringResource(R.string.record_listening)
                Phase.Transcribing -> stringResource(R.string.record_transcribing)
                Phase.Idle -> dictation.error?.let { stringResource(it.message) }.orEmpty()
            }
            Text(
                status,
                Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite },
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis
            )
            if (dictation.phase == Phase.Recording) {
                TextButton({ DictationService.discard(context) }) { Text(stringResource(R.string.record_discard)) }
            } else if (lastNote != null) {
                Key(
                    Icons.Rounded.ContentPaste,
                    stringResource(R.string.keyboard_paste_last),
                    Modifier.size(48.dp, 40.dp)
                ) {
                    actions.onInsert(lastNote.text)
                }
            }
        }
        Box(Modifier.fillMaxWidth().height(108.dp), Alignment.Center) {
            when (dictation.phase) {
                Phase.Idle -> RecordControl(stringResource(R.string.record_start), actions.onDictate)

                Phase.Transcribing -> LiveVoice(levels, active = false)

                Phase.Recording -> Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.weight(1f)) { LiveVoice(levels, active = true) }
                    Key(
                        Icons.Rounded.Check,
                        stringResource(R.string.record_finish),
                        Modifier.size(84.dp),
                        actions.onDictate
                    )
                }
            }
        }
        Row(Modifier.fillMaxWidth().height(48.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Key(
                Icons.Rounded.Keyboard,
                stringResource(R.string.keyboard_switch),
                Modifier.weight(1.4f),
                actions.onSwitchKeyboard
            )
            CharacterKey(",") { actions.onKey(KeyEvent.KEYCODE_COMMA) }
            val space = stringResource(R.string.keyboard_space)
            TextKey(space, space, Modifier.weight(4f)) { actions.onKey(KeyEvent.KEYCODE_SPACE) }
            CharacterKey(".") { actions.onKey(KeyEvent.KEYCODE_PERIOD) }
            BackspaceKey(Modifier.weight(1.4f)) { actions.onKey(KeyEvent.KEYCODE_DEL) }
            Key(
                Icons.AutoMirrored.Rounded.KeyboardReturn,
                stringResource(R.string.keyboard_enter),
                Modifier.weight(1.4f),
                actions.onEnter
            )
        }
    }
}

@Composable
private fun RowScope.CharacterKey(character: String, onClick: () -> Unit) =
    TextKey(character, character, Modifier.weight(1f), onClick)

@Composable
private fun TextKey(text: String, label: String, modifier: Modifier, onClick: () -> Unit) {
    Box(
        modifier.keyShape().clickable(role = Role.Button, onClickLabel = label, onClick = onClick),
        Alignment.Center
    ) { Text(text, maxLines = 1) }
}

@Composable
private fun Key(icon: ImageVector, label: String, modifier: Modifier, onClick: () -> Unit) {
    Box(modifier.keyShape().clickable(role = Role.Button, onClick = onClick), Alignment.Center) { Icon(icon, label) }
}

/** Keeps deleting while held. */
@Composable
private fun BackspaceKey(modifier: Modifier, onDelete: () -> Unit) {
    val scope = rememberCoroutineScope()
    val label = stringResource(R.string.keyboard_backspace)
    Box(
        modifier
            .keyShape()
            .semantics {
                role = Role.Button
                contentDescription = label
                onClick {
                    onDelete()
                    true
                }
            }
            .pointerInput(Unit) {
                awaitEachGesture {
                    awaitFirstDown()
                    onDelete()
                    val repeating = scope.launch {
                        delay(REPEAT_AFTER_MS)
                        while (true) {
                            onDelete()
                            delay(REPEAT_EVERY_MS)
                        }
                    }
                    waitForUpOrCancellation()
                    repeating.cancel()
                }
            },
        Alignment.Center
    ) { Icon(Icons.AutoMirrored.Rounded.Backspace, null) }
}

@Composable
private fun Modifier.keyShape() =
    height(48.dp).clip(RoundedCornerShape(14.dp)).background(MaterialTheme.colorScheme.onBackground.copy(alpha = 0.06f))

private const val REPEAT_AFTER_MS = 400L
private const val REPEAT_EVERY_MS = 50L
