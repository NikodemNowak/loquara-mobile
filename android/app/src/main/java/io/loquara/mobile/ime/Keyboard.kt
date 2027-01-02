package io.loquara.mobile.ime

import android.view.KeyEvent
import androidx.annotation.StringRes
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Backspace
import androidx.compose.material.icons.automirrored.rounded.KeyboardReturn
import androidx.compose.material.icons.outlined.Keyboard
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.onLongClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.dictation.OfferStep
import io.loquara.mobile.dictation.OfferSurface
import io.loquara.mobile.ui.components.pressable
import io.loquara.mobile.ui.theme.Theme
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

class KeyboardActions(
    val onDictate: () -> Unit,
    val onRestore: () -> Unit,
    val onPaste: (String) -> Unit,
    val onKey: (Int) -> Unit,
    val onEnter: () -> Unit,
    val onSwitchKeyboard: () -> Unit,
    val onChooseKeyboard: () -> Unit = {},
    /** Whether what was dictated still stands before the cursor, so that a better text can take its place. */
    val canReplace: (original: String) -> Boolean = { false },
    val onReplace: (original: String, text: String) -> Unit = { _, _ -> }
)

/** The words, the voice, and the few keys that dictated text needs. */
@Composable
fun Keyboard(app: LoquaraApp, isPassword: Boolean, actions: KeyboardActions) {
    val navBar = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    // Keep keys comfortably above both the gesture area (including when Samsung hides its hint)
    // and the three-button bar, without making the keyboard float too high.
    val bottomPadding = if (navBar >= 36.dp) navBar + 16.dp else maxOf(navBar + 20.dp, 28.dp)
    val state by app.dictation.state.collectAsStateWithLifecycle()
    val offer = state.offer?.takeIf { it.surface == OfferSurface.Keyboard && !isPassword }
    // Typing is not a no: the question makes room and waits as a small globe.
    var isCollapsed by remember(offer?.code, offer?.step) { mutableStateOf(false) }
    val collapse = { if (offer?.step == OfferStep.Asking) isCollapsed = true }
    Column(
        Modifier.fillMaxWidth().background(Theme.look.background).padding(bottom = bottomPadding)
    ) {
        KeyboardWords(
            app,
            isPassword,
            actions,
            Modifier.fillMaxWidth().height(64.dp),
            isCollapsed,
            onExpand = { isCollapsed = false }
        )
        VoiceStrip(
            app,
            isPassword,
            actions,
            Modifier.fillMaxWidth().height(72.dp),
            isQuiet = offer != null && !isCollapsed && hasMainAction(offer)
        )
        Row(
            Modifier.fillMaxWidth().padding(start = 6.dp, end = 6.dp, top = 4.dp).height(48.dp),
            Arrangement.spacedBy(6.dp)
        ) {
            IconKey(
                Icons.Outlined.Keyboard,
                R.string.keyboard_switch,
                R.string.keyboard_android_choose to actions.onChooseKeyboard,
                actions.onSwitchKeyboard
            )
            TextKey(",", 1f) {
                collapse()
                actions.onKey(KeyEvent.KEYCODE_COMMA)
            }
            TextKey(stringResource(R.string.keyboard_space), 4f) {
                collapse()
                actions.onKey(KeyEvent.KEYCODE_SPACE)
            }
            TextKey(".", 1f) {
                collapse()
                actions.onKey(KeyEvent.KEYCODE_PERIOD)
            }
            BackspaceKey {
                collapse()
                actions.onKey(KeyEvent.KEYCODE_DEL)
            }
            IconKey(Icons.AutoMirrored.Rounded.KeyboardReturn, R.string.keyboard_enter) {
                collapse()
                actions.onEnter()
            }
        }
    }
}

@Composable
private fun RowScope.TextKey(text: String, weight: Float, onClick: () -> Unit) = Box(
    Modifier.weight(weight).fillMaxHeight().pressable(onClick = onClick).background(Theme.look.key, KEY_SHAPE),
    Alignment.Center
) { Text(text, style = Theme.label, maxLines = 1) }

@Composable
private fun RowScope.IconKey(
    icon: ImageVector,
    @StringRes label: Int,
    long: Pair<Int, () -> Unit>? = null,
    onClick: () -> Unit
) {
    val longLabel = long?.let { stringResource(it.first) }
    Box(
        Modifier
            .weight(WIDE)
            .fillMaxHeight()
            .pressable(onLongClick = long?.second, onClick = onClick)
            .semantics {
                if (long == null) return@semantics
                onLongClick(longLabel) {
                    long.second()
                    true
                }
            }
            .background(Theme.look.quietKey, KEY_SHAPE),
        Alignment.Center
    ) { Icon(icon, stringResource(label)) }
}

/** Keeps deleting while held. */
@Composable
private fun RowScope.BackspaceKey(onDelete: () -> Unit) {
    val scope = rememberCoroutineScope()
    val delete by rememberUpdatedState(onDelete)
    val label = stringResource(R.string.keyboard_backspace)
    var isPressed by remember { mutableStateOf(false) }
    Box(
        Modifier
            .weight(WIDE)
            .fillMaxHeight()
            .semantics {
                role = Role.Button
                contentDescription = label
                onClick {
                    delete()
                    true
                }
            }
            .pointerInput(Unit) {
                awaitEachGesture {
                    awaitFirstDown()
                    isPressed = true
                    delete()
                    val repeating = scope.launch {
                        delay(REPEAT_AFTER_MS)
                        while (true) {
                            delete()
                            delay(REPEAT_EVERY_MS)
                        }
                    }
                    waitForUpOrCancellation()
                    repeating.cancel()
                    isPressed = false
                }
            }
            .alpha(if (isPressed) 0.5f else 1f),
        Alignment.Center
    ) {
        Box(Modifier.fillMaxSize().background(Theme.look.quietKey, KEY_SHAPE), Alignment.Center) {
            Icon(Icons.AutoMirrored.Outlined.Backspace, null)
        }
    }
}

private val KEY_SHAPE = RoundedCornerShape(9.dp)
private const val WIDE = 1.4f
private const val REPEAT_AFTER_MS = 400L
private const val REPEAT_EVERY_MS = 50L
