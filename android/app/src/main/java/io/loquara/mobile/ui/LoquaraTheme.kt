package io.loquara.mobile.ui

import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.abs
import kotlin.math.sin

object LoquaraColors {
    val Bg = Color(0xFF141414)
    val Chrome = Color(0xFF0F0F0F)
    val Surface = Color(0xFF1D1D1D)
    val SurfaceBorder = Color(0x17FFFFFF)
    val SurfaceRaised = Color(0xFF242424)
    val SurfaceActive = Color(0xFF323232)
    val TextPrimary = Color(0xFFF4F4F4)
    val TextMuted = Color(0xFFACACAC)
    val TextFaint = Color(0xFF8F8F8F)
    val Accent = Color(0xFFECECEC)
    val OnAccent = Color(0xFF141414)
    val Recording = Color(0xFFE6979B)
    val RecordingSoft = Color(0xFF382529)
    val Danger = Color(0xFFF29EA6)
    val Success = Color(0xFFA8CCB0)
    val SuccessSoft = Color(0xFF243328)
    val Warning = Color(0xFFE0C49A)
    val PillBg = Color(0xF0101010)
    val PillBorder = Color(0x2BFFFFFF)
}

private val LoquaraDarkColorScheme = darkColorScheme(
    primary = LoquaraColors.Accent,
    onPrimary = LoquaraColors.OnAccent,
    primaryContainer = LoquaraColors.SurfaceActive,
    onPrimaryContainer = LoquaraColors.TextPrimary,
    secondary = LoquaraColors.TextMuted,
    onSecondary = LoquaraColors.Bg,
    secondaryContainer = LoquaraColors.SurfaceRaised,
    onSecondaryContainer = LoquaraColors.TextPrimary,
    tertiary = LoquaraColors.Success,
    onTertiary = LoquaraColors.Bg,
    tertiaryContainer = LoquaraColors.SuccessSoft,
    onTertiaryContainer = LoquaraColors.Success,
    background = LoquaraColors.Bg,
    onBackground = LoquaraColors.TextPrimary,
    surface = LoquaraColors.Surface,
    onSurface = LoquaraColors.TextPrimary,
    surfaceVariant = LoquaraColors.SurfaceRaised,
    onSurfaceVariant = LoquaraColors.TextMuted,
    outline = LoquaraColors.SurfaceBorder,
    outlineVariant = LoquaraColors.PillBorder,
    error = LoquaraColors.Danger,
    onError = LoquaraColors.Bg,
    errorContainer = LoquaraColors.RecordingSoft,
    onErrorContainer = LoquaraColors.Recording,
)

private val LoquaraTypography = Typography(
    headlineSmall = TextStyle(
        fontSize = 22.sp,
        lineHeight = 28.sp,
        fontWeight = FontWeight.SemiBold,
        letterSpacing = (-0.3).sp,
        color = LoquaraColors.TextPrimary,
    ),
    titleMedium = TextStyle(
        fontSize = 16.sp,
        lineHeight = 22.sp,
        fontWeight = FontWeight.SemiBold,
        letterSpacing = (-0.1).sp,
        color = LoquaraColors.TextPrimary,
    ),
    titleSmall = TextStyle(
        fontSize = 14.sp,
        lineHeight = 20.sp,
        fontWeight = FontWeight.Medium,
        color = LoquaraColors.TextPrimary,
    ),
    bodyMedium = TextStyle(
        fontSize = 14.sp,
        lineHeight = 21.sp,
        fontWeight = FontWeight.Normal,
        color = LoquaraColors.TextPrimary,
    ),
    bodySmall = TextStyle(
        fontSize = 12.sp,
        lineHeight = 16.sp,
        fontWeight = FontWeight.Normal,
        color = LoquaraColors.TextMuted,
    ),
    labelMedium = TextStyle(
        fontSize = 12.sp,
        lineHeight = 16.sp,
        fontWeight = FontWeight.Medium,
        letterSpacing = 0.2.sp,
        color = LoquaraColors.TextMuted,
    ),
    labelSmall = TextStyle(
        fontSize = 11.sp,
        lineHeight = 14.sp,
        fontWeight = FontWeight.Medium,
        letterSpacing = 0.2.sp,
        color = LoquaraColors.TextFaint,
    ),
)

@Composable
fun LoquaraTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = LoquaraDarkColorScheme,
        typography = LoquaraTypography,
        content = content,
    )
}

@Composable
fun LoquaraCard(
    modifier: Modifier = Modifier,
    containerColor: Color = LoquaraColors.Surface,
    borderColor: Color = LoquaraColors.SurfaceBorder,
    shape: Shape = RoundedCornerShape(16.dp),
    onClick: (() -> Unit)? = null,
    content: @Composable ColumnScope.() -> Unit,
) {
    val clickMod = if (onClick != null) Modifier.clip(shape).clickable(onClick = onClick) else Modifier
    Surface(
        modifier = modifier.fillMaxWidth().then(clickMod),
        shape = shape,
        color = containerColor,
        border = BorderStroke(1.dp, borderColor),
    ) {
        Column(
            modifier = Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
            content = content,
        )
    }
}

@Composable
fun LoquaraPillBadge(
    text: String,
    modifier: Modifier = Modifier,
    containerColor: Color = LoquaraColors.PillBg,
    contentColor: Color = LoquaraColors.TextMuted,
    borderColor: Color = LoquaraColors.PillBorder,
    dotColor: Color? = null,
) {
    Row(
        modifier = modifier
            .clip(CircleShape)
            .background(containerColor)
            .border(1.dp, borderColor, CircleShape)
            .padding(horizontal = 10.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        if (dotColor != null) {
            Box(
                modifier = Modifier
                    .size(6.dp)
                    .clip(CircleShape)
                    .background(dotColor)
            )
        }
        Text(
            text = text,
            style = MaterialTheme.typography.labelSmall,
            color = contentColor,
            maxLines = 1,
        )
    }
}

/**
 * Minimal rounded-bar waveform brand icon matching desktop Loquara.
 */
@Composable
fun LoquaraMark(
    modifier: Modifier = Modifier,
    size: Dp = 24.dp,
    color: Color = LoquaraColors.Accent,
) {
    val barHeights = floatArrayOf(0.36f, 0.72f, 1.0f, 0.64f, 0.36f)
    Canvas(modifier = modifier.size(size)) {
        val barCount = barHeights.size
        val slot = this.size.width / barCount
        val barWidth = slot * 0.56f
        val corner = CornerRadius(barWidth / 2f, barWidth / 2f)
        for (i in 0 until barCount) {
            val h = this.size.height * barHeights[i]
            val x = i * slot + (slot - barWidth) / 2f
            val y = (this.size.height - h) / 2f
            drawRoundRect(
                color = color,
                topLeft = Offset(x, y),
                size = Size(barWidth, h),
                cornerRadius = corner,
            )
        }
    }
}

/**
 * Smooth multi-bar animated Canvas waveform reacting to live RMS audio level.
 */
@Composable
fun LoquaraWaveform(
    level: Float,
    isActive: Boolean,
    modifier: Modifier = Modifier,
    barCount: Int = 24,
    activeColor: Color = LoquaraColors.Recording,
    idleColor: Color = LoquaraColors.SurfaceActive,
) {
    val smoothLevel by animateFloatAsState(
        targetValue = if (isActive) level.coerceIn(0f, 1f) else 0f,
        animationSpec = tween(durationMillis = 80),
        label = "waveformLevel",
    )
    val infiniteTransition = rememberInfiniteTransition(label = "waveformPhase")
    val phase by infiniteTransition.animateFloat(
        initialValue = 0f,
        targetValue = (Math.PI * 2.0).toFloat(),
        animationSpec = infiniteRepeatable(
            animation = tween(durationMillis = 1400, easing = LinearEasing),
            repeatMode = RepeatMode.Restart,
        ),
        label = "phase",
    )

    Canvas(modifier = modifier) {
        val slot = size.width / barCount
        val barWidth = (slot * 0.48f).coerceAtLeast(2.dp.toPx())
        val corner = CornerRadius(barWidth / 2f, barWidth / 2f)
        val center = (barCount - 1) / 2f
        val minHeight = 4.dp.toPx()
        val maxHeight = size.height.coerceAtLeast(minHeight)

        for (i in 0 until barCount) {
            val dist = abs(i - center) / center.coerceAtLeast(1f)
            val envelope = (1f - dist * dist * 0.65f).coerceIn(0.25f, 1f)
            val wave = if (isActive) {
                val s = (sin(phase + i * 0.55f) * 0.5f + 0.5f)
                (0.18f + smoothLevel * 0.82f) * (0.45f + 0.55f * s) * envelope
            } else {
                0.12f * envelope
            }
            val barH = (minHeight + (maxHeight - minHeight) * wave).coerceIn(minHeight, maxHeight)
            val x = i * slot + (slot - barWidth) / 2f
            val y = (size.height - barH) / 2f
            val color = if (isActive) {
                activeColor.copy(alpha = (0.45f + 0.55f * wave).coerceIn(0.35f, 1f))
            } else {
                idleColor
            }
            drawRoundRect(
                color = color,
                topLeft = Offset(x, y),
                size = Size(barWidth, barH),
                cornerRadius = corner,
            )
        }
    }
}
