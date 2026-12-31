package io.loquara.mobile.ui.light

import android.os.Build
import android.view.View
import androidx.annotation.RequiresApi
import androidx.compose.foundation.layout.Spacer
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.platform.LocalView
import io.loquara.mobile.ui.theme.Theme
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin

/**
 * How a wave looks, in dp.
 *
 * @property swing how far a loud voice goes
 * @property line half the thickness of the line
 * @property reach length of the wave as a part of the width, and at most
 * @property fade where the line fades at both ends, 0 when it runs from edge to edge
 */
internal data class WaveStyle(
    val page: Color,
    val isDark: Boolean,
    val swing: Float,
    val line: Float,
    val reach: Float,
    val longest: Float,
    val fade: Float
) {
    fun unit(width: Float) = min(width * reach, longest)
}

/** The voice as a line of light. It opens with a dictation, closes after it, and rests without drawing. */
@Composable
fun LiveWave(level: (nanos: Long) -> Float, isOn: Boolean, modifier: Modifier = Modifier) {
    val look = Theme.look
    Wave(WaveStyle(look.background, look.isDark, 92f, 5.7f, 0.72f, 420f, 0f), level, isOn, modifier)
}

/** The same between two buttons. */
@Composable
fun StripWave(level: (nanos: Long) -> Float, isOn: Boolean, modifier: Modifier = Modifier) {
    val look = Theme.look
    Wave(WaveStyle(look.background, look.isDark, 27f, 1.9f, 0.405f, 180f, 34f), level, isOn, modifier)
}

@Composable
private fun Wave(style: WaveStyle, level: (nanos: Long) -> Float, isOn: Boolean, modifier: Modifier) {
    val isCalm = isCalm()
    val motion = remember { WaveMotion() }
    val painter = remember(style) { WavePainter(style) }
    // Read only while drawing, so a new frame neither composes nor measures anything.
    val frame = remember { mutableLongStateOf(0) }
    val currentLevel by rememberUpdatedState(level)

    LaunchedEffect(isOn, isCalm) {
        if (isCalm) {
            motion.hold(isOn)
            frame.longValue++
            return@LaunchedEffect
        }
        val advance = { now: Long ->
            motion.advance(now, currentLevel(now), isOn)
            frame.longValue = now
        }
        // Let it come to rest first.
        while (isOn || !motion.isClosed) withFrameNanos(advance)
    }
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.VANILLA_ICE_CREAM && isOn && !isCalm) FastFrames()

    Spacer(
        modifier.drawBehind {
            // Asks to be drawn again with the next frame.
            frame.longValue
            painter.draw(this, motion)
        }
    )
}

/** Screens that change their pace by themselves would take a slow wave for something unimportant. */
@RequiresApi(Build.VERSION_CODES.VANILLA_ICE_CREAM)
@Composable
private fun FastFrames() {
    val view = LocalView.current
    DisposableEffect(view) {
        view.requestedFrameRate = View.REQUESTED_FRAME_RATE_CATEGORY_HIGH
        onDispose { view.requestedFrameRate = View.REQUESTED_FRAME_RATE_CATEGORY_DEFAULT }
    }
}

private class WavePainter(style: WaveStyle) {
    private val shader = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) WaveShader(style) else null
    private val mesh by lazy(LazyThreadSafetyMode.NONE) { WaveMesh(style) }

    fun draw(scope: DrawScope, motion: WaveMotion) {
        if (motion.open < 0.004f) return
        val (width, height) = scope.size
        scope.drawIntoCanvas {
            val canvas = it.nativeCanvas
            if (
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && canvas.isHardwareAccelerated && shader != null
            ) {
                shader.draw(canvas, width, height, scope.density, motion)
            } else {
                mesh.draw(canvas, width, height, scope.density, motion)
            }
        }
    }
}

/** Something like syllables and pauses at [nanos], for a wave without a voice. */
fun demoLoudness(nanos: Long): Float {
    val time = nanos / 1e9 % (200 * PI)
    val syllables = abs(sin(time * 8.3 + sin(time * 2.1) * 1.4)).pow(1.3)
    val phrase = 0.55 + 0.45 * sin(time * 3.7 - 0.8) * cos(time * 1.3)
    return ((0.3 + 0.7 * syllables) * (0.35 + 0.75 * phrase)).toFloat().coerceIn(0.05f, 0.8f)
}
