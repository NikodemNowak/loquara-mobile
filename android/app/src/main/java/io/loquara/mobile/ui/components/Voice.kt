package io.loquara.mobile.ui.components

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import io.loquara.mobile.notes.VoiceTrace

/** The one form that stands for the voice: the button, the live recording and the trace of a note. */
@Composable
fun RecordControl(label: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    Box(
        modifier
            .size(84.dp)
            .clip(CircleShape)
            .background(MaterialTheme.colorScheme.primary)
            .clickable(role = Role.Button, onClick = onClick),
        Alignment.Center
    ) { Icon(Icons.Rounded.Mic, label, Modifier.size(32.dp), tint = MaterialTheme.colorScheme.onPrimary) }
}

@Composable
fun LiveVoice(levels: List<Float>, active: Boolean) {
    val color = MaterialTheme.colorScheme.primary
    Canvas(Modifier.fillMaxWidth().height(200.dp)) {
        val recent = levels.takeLast(LIVE_BARS)
        bars(List(LIVE_BARS - recent.size) { 0f } + recent, if (active) color else color.copy(alpha = 0.5f))
    }
}

@Composable
fun TraceView(trace: VoiceTrace, active: Boolean, large: Boolean = false) {
    val color = if (active) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outline
    Canvas(if (large) Modifier.size(220.dp, 56.dp) else Modifier.size(96.dp, 20.dp)) {
        bars(trace.bars.map { it / 100f }, color)
    }
}

@Composable
fun HeroVoice() {
    val color = MaterialTheme.colorScheme.primary
    Canvas(Modifier.size(260.dp, 160.dp)) { bars(HERO, color) }
}

private fun DrawScope.bars(levels: List<Float>, color: Color) {
    if (levels.isEmpty()) return
    val step = size.width / levels.size
    val width = step * 0.55f
    levels.forEachIndexed { index, level ->
        val half = (size.height - width) / 2 * level
        val x = (index + 0.5f) * step
        drawLine(color, Offset(x, center.y - half), Offset(x, center.y + half + 0.1f), width, StrokeCap.Round)
    }
}

private const val LIVE_BARS = 40
private val HERO = listOf(0.2f, 0.5f, 0.35f, 0.8f, 1f, 0.6f, 0.75f, 0.4f, 0.55f, 0.2f)
