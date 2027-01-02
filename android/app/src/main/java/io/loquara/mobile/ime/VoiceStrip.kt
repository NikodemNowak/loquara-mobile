package io.loquara.mobile.ime

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.unit.dp
import androidx.compose.ui.util.lerp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.dictation.DictationService
import io.loquara.mobile.dictation.Phase
import io.loquara.mobile.ui.components.Announcement
import io.loquara.mobile.ui.components.IconAction
import io.loquara.mobile.ui.components.pressable
import io.loquara.mobile.ui.light.StripWave
import io.loquara.mobile.ui.theme.Theme

/**
 * One wide button to dictate. While the user speaks, it makes room for their voice, and then for a way back if they
 * threw it away. So a second tap on the cross does not start the next dictation.
 */
@Composable
fun VoiceStrip(
    app: LoquaraApp,
    isPassword: Boolean,
    actions: KeyboardActions,
    modifier: Modifier = Modifier,
    isQuiet: Boolean = false
) {
    val context = LocalContext.current
    val state by app.dictation.state.collectAsStateWithLifecycle()
    val isRecording = state.phase == Phase.Recording
    Box(modifier.padding(horizontal = 8.dp)) {
        StripWave(
            { app.dictation.level.value },
            isRecording,
            Modifier.fillMaxSize().padding(start = 48.dp, end = 64.dp)
        )
        AnimatedVisibility(isRecording, Modifier.align(Alignment.CenterStart), fadeIn(), fadeOut()) {
            IconAction(Icons.Rounded.Close, R.string.record_discard) { DictationService.discard(context) }
        }
        AnimatedVisibility(
            state.canRestore,
            Modifier.fillMaxSize().padding(start = 8.dp, end = 68.dp),
            // Once the cross and the voice are out of the way.
            fadeIn(tween(200, delayMillis = 200)),
            fadeOut()
        ) { Discarded(actions.onRestore) }
        DictateCapsule(
            state.phase,
            isEnabled = isRecording || state.phase == Phase.Idle && !isPassword,
            isRound = state.phase != Phase.Idle || state.canRestore,
            Modifier.align(Alignment.CenterEnd),
            actions.onDictate,
            isQuiet && state.phase == Phase.Idle && !state.canRestore
        )
    }
}

@Composable
private fun Discarded(onRestore: () -> Unit) = Row(verticalAlignment = Alignment.CenterVertically) {
    val text = stringResource(R.string.record_discarded)
    Announcement(text)
    Text(text, Modifier.weight(1f).padding(end = 12.dp), style = Theme.caption, maxLines = 1)
    Chip(stringResource(R.string.record_restore), onClick = onRestore)
}

@Composable
private fun DictateCapsule(
    phase: Phase,
    isEnabled: Boolean,
    isRound: Boolean,
    modifier: Modifier,
    onClick: () -> Unit,
    isQuiet: Boolean
) {
    val look = Theme.look
    // Grey while a white action stands beside it.
    val (fill, sign) = if (isQuiet) look.quietAction to look.text else look.text to look.background
    val round by animateFloatAsState(if (isRound) 1f else 0f, tween(260), label = "capsule")
    val busy by animateFloatAsState(if (phase == Phase.Idle) 0f else 1f, tween(260), label = "sign")
    val label = stringResource(phase.label)
    Box(
        modifier
            .layout { measurable, constraints ->
                val width = lerp(constraints.maxWidth, CAPSULE.roundToPx(), round)
                val placeable = measurable.measure(constraints.copy(minWidth = width, maxWidth = width))
                layout(width, placeable.height) { placeable.place(0, 0) }
            }
            .height(CAPSULE)
            .pressable(enabled = isEnabled, onClick = onClick)
            // Not beside the words below: a reader would get the label as a separate node that never changes.
            .clearAndSetSemantics { contentDescription = label }
            .alpha(if (isEnabled) 1f else 0.4f)
            .background(fill, CircleShape),
        Alignment.Center
    ) {
        Row(
            // Gone before the button gets too narrow for it.
            Modifier.fillMaxHeight().graphicsLayer { alpha = 1 - 2 * round },
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(Icons.Rounded.Mic, null, Modifier.size(24.dp), tint = sign)
            Text(
                stringResource(R.string.record_start),
                Modifier.padding(start = 8.dp, end = 6.dp),
                style = Theme.label,
                color = sign,
                maxLines = 1,
                softWrap = false
            )
        }
        Icon(
            Icons.Rounded.Mic,
            null,
            Modifier.size(26.dp).graphicsLayer { alpha = (2 * round - 1) * (1 - 2 * busy) },
            tint = sign
        )
        Icon(
            Icons.Rounded.Check,
            null,
            Modifier.size(26.dp).graphicsLayer { alpha = 2 * busy - 1 },
            tint = sign
        )
    }
}

private val CAPSULE = 56.dp
