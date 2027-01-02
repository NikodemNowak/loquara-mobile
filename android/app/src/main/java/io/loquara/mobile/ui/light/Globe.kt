package io.loquara.mobile.ui.light

import android.graphics.Bitmap
import android.graphics.BlurMaskFilter
import android.graphics.Canvas as AndroidCanvas
import android.graphics.Color as AndroidColor
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.Dp
import androidx.core.graphics.createBitmap
import io.loquara.mobile.ui.theme.Theme
import kotlin.math.PI
import kotlin.math.acos
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin

// A globe drawn in light: the outline, one meridian, and the wave as the equator. White on the left, its
// colours part on the right. Plain strokes added together.

/**
 * @property progress of a download, drawn along the outline
 * @property wave how high the equator rises, as a part of the radius
 * @property turn half the width of the meridian, as a part of the radius
 * @property isColourless nothing is coming: no colour
 */
data class GlobeShape(
    val progress: Float? = null,
    val wave: Float = 0.2f,
    val phase: Float = 0f,
    val turn: Float = RESTING_TURN,
    val isColourless: Boolean = false
)

private const val RESTING_TURN = 0.55f
private const val COPIES = 24
private const val STEPS = 72
private const val SMALL = 30f
private const val TWO_PI = (2 * PI).toFloat()

/** Room around a globe of [size] pixels for the parted colours and the halo. */
fun globePadding(size: Float) = size * 0.22f

/**
 * A still picture of the globe, [size] dp across, with [globePadding] around it.
 *
 * @param isLight for a light page, on which the globe is dark ink
 */
fun globeBitmap(size: Float, density: Float, isLight: Boolean, shape: GlobeShape): Bitmap {
    val pixels = size * density
    val side = (pixels + 2 * globePadding(pixels)).roundToInt()
    val centre = side / 2f
    val radius = pixels / 2 * 0.94f
    val spread = when {
        shape.isColourless -> 0f
        size <= SMALL -> 0.5f
        else -> 1f
    }
    val line = when {
        size <= SMALL -> 1.7f
        size < 50 -> 2.1f
        else -> size * 0.045f
    }
    val light = createBitmap(side, side)
    val canvas = AndroidCanvas(light)
    canvas.drawColor(AndroidColor.BLACK)
    val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = line * density
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
        xfermode = PorterDuffXfermode(PorterDuff.Mode.ADD)
    }
    val path = Path()

    fun strokes(amount: Float, point: (part: Float, shift: Float) -> Pair<Float, Float>) {
        repeat(COPIES) { copy ->
            val k = (copy + 0.5f) / COPIES
            val colour = tint(k, 1f)
            fun channel(value: Int) = (value * LARGEST_TINT * 1.55f / COPIES * amount).roundToInt().coerceAtMost(255)
            paint.color = AndroidColor.rgb(
                channel(AndroidColor.red(colour)),
                channel(AndroidColor.green(colour)),
                channel(AndroidColor.blue(colour))
            )
            path.rewind()
            for (step in 0..STEPS) {
                val (x, y) = point(step / STEPS.toFloat(), k - 0.5f)
                if (step == 0) path.moveTo(x, y) else path.lineTo(x, y)
            }
            canvas.drawPath(path, paint)
        }
    }

    fun around(angle: Float, x: Float, y: Float) = (centre + sin(angle) * x) to (centre - cos(angle) * y)

    val progress = shape.progress
    fun ring(end: Float) = { part: Float, shift: Float ->
        val u = part * end
        val apart = if (progress == null) {
            smooth(0.14f, 0.34f, u) * smooth(0.64f, 0.42f, u)
        } else {
            smooth(min(0.24f, end * 0.8f), 0.08f, end - u) * smooth(0f, 0.05f, end - u)
        } * spread
        val bend = if (progress == null) 0f else 0.1f
        val r = radius * (1 + shift * 0.2f * apart)
        around(u * TWO_PI + shift * bend * apart, r, r)
    }
    if (progress == null) {
        strokes(1f, ring(1f))
    } else {
        strokes(0.27f) { part, _ -> around(part * TWO_PI, radius, radius) }
        if (progress > 0) strokes(1f, ring(progress))
    }
    strokes(0.8f) { part, _ -> around(part * TWO_PI, radius * shape.turn, radius) }
    val height = shape.wave * radius
    strokes(1f) { part, shift ->
        val x = -1 + 2 * part
        val apart = smooth(-0.15f, 0.95f, x) * spread
        val envelope = max(0f, 1 - x * x).pow(0.62f)
        val bent = x * 3.5f * (1 + shift * 0.3f * apart) + shape.phase + shift * 1.7f * apart
        (centre + x * radius) to (centre - envelope * height * 1.55f * sin(bent))
    }
    develop(light, isLight)
    return if (isLight || size <= SMALL) light else withHalo(light, pixels)
}

/** The light that was collected on black becomes colour and alpha, or on a light page dark ink. */
private fun develop(light: Bitmap, isLight: Boolean) {
    val side = light.width
    val pixels = IntArray(side * side)
    light.getPixels(pixels, 0, side, 0, 0, side, side)
    for (i in pixels.indices) {
        val red = AndroidColor.red(pixels[i])
        val green = AndroidColor.green(pixels[i])
        val blue = AndroidColor.blue(pixels[i])
        val most = maxOf(red, green, blue)
        if (most == 0) {
            pixels[i] = 0
            continue
        }
        val dark = if (isLight) {
            smooth(0.35f, 0.95f, minOf(red, green, blue) / most.toFloat()) * smooth(20f, 150f, most.toFloat())
        } else {
            0f
        }

        fun channel(value: Int, ink: Float): Int {
            val colour = value / most.toFloat()
            val shown = if (isLight) colour * 0.82f * (1 - dark) + ink * dark else colour
            return (255 * shown).roundToInt()
        }
        pixels[i] = AndroidColor.argb(most, channel(red, 0.06f), channel(green, 0.07f), channel(blue, 0.075f))
    }
    light.setPixels(pixels, 0, side, 0, 0, side, side)
}

private fun withHalo(globe: Bitmap, size: Float): Bitmap {
    val offset = IntArray(2)
    val blur = Paint().apply { maskFilter = BlurMaskFilter(size * 0.1f, BlurMaskFilter.Blur.NORMAL) }
    val glow = globe.extractAlpha(blur, offset)
    val out = createBitmap(globe.width, globe.height)
    val canvas = AndroidCanvas(out)
    val white = Paint().apply { color = AndroidColor.argb(46, 255, 255, 255) }
    canvas.drawBitmap(glow, offset[0].toFloat(), offset[1].toFloat(), white)
    canvas.drawBitmap(globe, 0f, 0f, null)
    return out
}

/**
 * The globe of a language that is asked about or downloaded. It is decoration: the words next to it say
 * everything, also to a screen reader.
 *
 * @param isGreeting it turns once when it appears
 * @param isReading the wave moves
 */
@Composable
fun Globe(
    size: Dp,
    modifier: Modifier = Modifier,
    progress: Float? = null,
    isColourless: Boolean = false,
    isGreeting: Boolean = false,
    isReading: Boolean = false
) {
    val isCalm = isCalm()
    val isLight = !Theme.look.isDark
    val density = LocalDensity.current.density
    val turned = remember { Animatable(if (isGreeting && !isCalm) 0f else 1f) }
    LaunchedEffect(Unit) { turned.animateTo(1f, tween(GREETING_MS, easing = LinearEasing)) }
    // Both move in steps: a picture is made for each step, not for each frame.
    val turnStep by remember { derivedStateOf { (turned.value * TURN_STEPS).roundToInt() } }
    val waveStep = if (isReading && !isCalm) movingStep() else 0
    val shape = GlobeShape(
        progress = progress,
        wave = if (isReading) 0.3f else 0.2f,
        phase = if (isReading) 2.4f + waveStep * TWO_PI / WAVE_STEPS else 0f,
        turn = cos(acos(RESTING_TURN) + FastOutSlowInEasing.transform(turnStep.toFloat() / TURN_STEPS) * TWO_PI),
        isColourless = isColourless
    )
    // The wave goes round, so its pictures are made once and shown again.
    val wavePictures = remember(isReading, isLight, density, size) { arrayOfNulls<ImageBitmap>(WAVE_STEPS) }
    val draw = { globeBitmap(size.value, density, isLight, shape).asImageBitmap() }
    val picture = remember(shape, isLight, density, size) {
        if (isReading && turnStep == TURN_STEPS) {
            wavePictures[waveStep] ?: draw().also {
                wavePictures[waveStep] = it
            }
        } else {
            draw()
        }
    }
    Canvas(modifier.size(size).clearAndSetSemantics {}) {
        val padding = (picture.width - this.size.width) / 2
        drawImage(picture, Offset(-padding, -padding))
    }
}

@Composable
private fun movingStep(): Int {
    val phase = rememberInfiniteTransition(label = "wave").animateFloat(
        0f,
        WAVE_STEPS.toFloat(),
        infiniteRepeatable(tween(WAVE_MS, easing = LinearEasing), RepeatMode.Restart),
        label = "phase"
    )
    val step by remember { derivedStateOf { phase.value.toInt() % WAVE_STEPS } }
    return step
}

private const val GREETING_MS = 2_400
private const val WAVE_MS = 1_800

/** 20 a second while it turns, and 13 for the wave. */
private const val TURN_STEPS = 48
private const val WAVE_STEPS = 24
