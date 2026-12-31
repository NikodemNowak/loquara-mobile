package io.loquara.mobile.ui.components

import androidx.annotation.StringRes
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import io.loquara.mobile.R
import io.loquara.mobile.dictation.Phase
import io.loquara.mobile.ui.theme.Theme

/** Answers a finger at once, without any other decoration. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun Modifier.pressable(
    enabled: Boolean = true,
    scale: Float = 1f,
    role: Role? = Role.Button,
    onClickLabel: String? = null,
    onLongClick: (() -> Unit)? = null,
    onClick: () -> Unit
): Modifier {
    val source = remember { MutableInteractionSource() }
    val isPressed by source.collectIsPressedAsState()
    return graphicsLayer {
        if (!isPressed) return@graphicsLayer
        if (scale == 1f) alpha = 0.5f
        scaleX = scale
        scaleY = scale
    }.combinedClickable(
        source,
        indication = null,
        enabled = enabled,
        onClickLabel = onClickLabel,
        role = role,
        onLongClick = onLongClick,
        onClick = onClick
    )
}

/** The round button that starts and finishes dictation, everywhere: a microphone, then a check mark. */
@Composable
fun DictateButton(phase: Phase, modifier: Modifier = Modifier, size: Dp = 72.dp, onClick: () -> Unit) {
    val label = stringResource(
        when (phase) {
            Phase.Idle -> R.string.record_start
            Phase.Recording -> R.string.record_finish
            Phase.Transcribing -> R.string.record_transcribing
        }
    )
    Box(
        modifier
            .size(size)
            .pressable(enabled = phase != Phase.Transcribing, scale = 0.92f, onClick = onClick)
            .semantics { contentDescription = label }
            .alpha(if (phase == Phase.Transcribing) 0.4f else 1f)
            .background(Theme.look.text, CircleShape),
        Alignment.Center
    ) {
        AnimatedContent(
            phase == Phase.Idle,
            transitionSpec = { fadeIn() + scaleIn(initialScale = 0.6f) togetherWith fadeOut() + scaleOut() },
            label = "sign"
        ) { isIdle ->
            Icon(
                if (isIdle) Icons.Rounded.Mic else Icons.Rounded.Check,
                null,
                Modifier.size(size * 0.46f),
                tint = Theme.look.background
            )
        }
    }
}

/** The main action of a page, or a quieter one next to it. */
@Composable
fun CapsuleButton(
    text: String,
    modifier: Modifier = Modifier,
    isMain: Boolean = true,
    enabled: Boolean = true,
    onClick: () -> Unit
) {
    val look = Theme.look
    Box(
        modifier
            .then(if (isMain) Modifier.fillMaxWidth() else Modifier)
            .pressable(enabled, onClick = onClick)
            .alpha(if (enabled) 1f else DISABLED)
            .clip(CircleShape)
            .background(if (isMain) look.text else look.fill)
            .heightIn(min = if (isMain) 54.dp else 48.dp)
            .padding(horizontal = 20.dp, vertical = 8.dp),
        Alignment.Center
    ) {
        Text(
            text,
            style = Theme.label,
            color = if (isMain) look.background else look.text,
            textAlign = TextAlign.Center
        )
    }
}

/** A word that can be tapped. */
@Composable
fun TextAction(text: String, modifier: Modifier = Modifier, onClick: () -> Unit) {
    Box(modifier.pressable(onClick = onClick).heightIn(min = 48.dp), Alignment.Center) {
        Text(text, style = Theme.label)
    }
}

@Composable
fun IconAction(icon: ImageVector, @StringRes label: Int, modifier: Modifier = Modifier, onClick: () -> Unit) =
    IconAction(icon, stringResource(label), modifier, onClick = onClick)

@Composable
fun IconAction(
    icon: ImageVector,
    label: String,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    onClick: () -> Unit
) {
    Box(
        modifier.size(48.dp).pressable(enabled, onClick = onClick).alpha(if (enabled) 1f else DISABLED),
        Alignment.Center
    ) { Icon(icon, label, tint = Theme.look.text) }
}

/** Two sliders, for the settings. */
@Composable
fun SlidersAction(label: String, onClick: () -> Unit) {
    val color = Theme.look.text
    Box(
        Modifier.size(48.dp).pressable(onClick = onClick).semantics { contentDescription = label },
        Alignment.Center
    ) {
        Canvas(Modifier.size(23.dp, 18.dp)) {
            val radius = size.height * 0.19f
            val line = 1.8.dp.toPx()
            for ((knob, y) in listOf(0.64f to radius, 0.36f to size.height - radius)) {
                val x = size.width * knob
                drawLine(color, Offset(0f, y), Offset(x - radius, y), line, StrokeCap.Round)
                drawCircle(color, radius, Offset(x, y), style = Stroke(line))
                drawLine(color, Offset(x + radius, y), Offset(size.width, y), line, StrokeCap.Round)
            }
        }
    }
}

/** Lets a page fade out behind the controls at the bottom of the screen. [height]: of the soft edge. */
@Composable
fun Modifier.bottomFade(height: Dp): Modifier {
    val page = Theme.look.background
    return background(
        with(LocalDensity.current) {
            Brush.verticalGradient(listOf(page.copy(alpha = 0f), page), endY = height.toPx())
        }
    )
}

const val DISABLED = 0.35f
