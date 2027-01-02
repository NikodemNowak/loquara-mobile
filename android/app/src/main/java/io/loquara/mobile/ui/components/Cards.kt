package io.loquara.mobile.ui.components

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.core.LinearOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalAccessibilityManager
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import io.loquara.mobile.ui.theme.Theme

/** The one shape of every message above the buttons. */
@Composable
fun MessageCard(modifier: Modifier = Modifier, bottom: Dp = 12.dp, content: @Composable ColumnScope.() -> Unit) {
    val look = Theme.look
    val shape = RoundedCornerShape(28.dp)
    Column(
        modifier
            .fillMaxWidth()
            // The notes are gone where the card begins, so none of them ends against its edge.
            .bottomFade(FADE, below = 48.dp + bottom)
            .padding(start = 14.dp, top = FADE, end = 14.dp, bottom = bottom)
            .shadow(if (look.isDark) 0.dp else 12.dp, shape, ambientColor = SHADOW, spotColor = SHADOW)
            .background(look.card, shape)
            .border(1.dp, look.cardEdge, shape),
        content = content
    )
}

/**
 * Where a card is, or none. It comes up a little as it fades in, and only fades out.
 *
 * @param kind what stays the same while the card only says something new
 */
@Composable
fun <T : Any> CardSlot(
    shown: T?,
    modifier: Modifier = Modifier,
    kind: (T) -> Any = { Unit },
    card: @Composable (T) -> Unit
) {
    val rise = with(LocalDensity.current) { 8.dp.roundToPx() }
    AnimatedContent(
        shown,
        modifier.fillMaxWidth(),
        transitionSpec = {
            val spec = tween<Float>(IN_MS, easing = LinearOutSlowInEasing)
            fadeIn(spec) + slideInVertically(tween(IN_MS, easing = LinearOutSlowInEasing)) { rise } togetherWith
                fadeOut(tween(OUT_MS)) using SizeTransform(clip = false)
        },
        contentAlignment = Alignment.BottomCenter,
        contentKey = { it?.let(kind) },
        label = "card"
    ) { content -> if (content != null) card(content) }
}

/** How long a message with an undo stays: longer for those who need more time, as set in the phone. */
@Composable
fun rememberUndoMillis(): Long = LocalAccessibilityManager.current?.calculateRecommendedTimeoutMillis(
    UNDO_MS,
    containsText = true,
    containsControls = true
) ?: UNDO_MS

private const val UNDO_MS = 6_000L
private const val IN_MS = 180
private const val OUT_MS = 120

/** A short message with what can be done about it in one row. */
@Composable
fun CompactCard(text: String, bottom: Dp = 12.dp, actions: @Composable RowScope.() -> Unit) {
    MessageCard(bottom = bottom) {
        Row(
            Modifier.heightIn(min = 64.dp).padding(start = 20.dp, top = 8.dp, end = 8.dp, bottom = 8.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Announcement(text)
            Text(text, Modifier.weight(1f).padding(end = 12.dp), style = Theme.label)
            actions()
        }
    }
}

/** A button on a card: white for what is asked for, grey for the rest. */
@Composable
fun CardButton(
    text: String,
    modifier: Modifier = Modifier,
    isMain: Boolean = false,
    height: Dp = 48.dp,
    onClick: () -> Unit
) {
    val look = Theme.look
    Box(
        modifier
            .pressable(onClick = onClick)
            .heightIn(min = 48.dp)
            .padding(vertical = (48.dp - height) / 2)
            .clip(CircleShape)
            .background(if (isMain) look.text else look.cardButton)
            .heightIn(min = height)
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

/** Buttons side by side, or on top of each other where large text needs the width. */
@Composable
fun CardButtons(secondary: @Composable (Modifier) -> Unit, main: (@Composable (Modifier) -> Unit)? = null) {
    val modifier = Modifier.padding(top = 18.dp)
    when {
        main == null -> secondary(modifier.fillMaxWidth())

        LocalDensity.current.fontScale >= LARGE_TEXT -> Column(modifier, Arrangement.spacedBy(8.dp)) {
            main(Modifier.fillMaxWidth())
            secondary(Modifier.fillMaxWidth())
        }

        else -> Row(modifier, Arrangement.spacedBy(8.dp)) {
            secondary(Modifier.weight(1f))
            main(Modifier.weight(1.35f))
        }
    }
}

private val FADE = 40.dp
private const val LARGE_TEXT = 1.5f
private val SHADOW = Color(0x661A2A3A)
