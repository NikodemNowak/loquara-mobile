package io.loquara.mobile.ui.light

import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Build
import androidx.core.graphics.createBitmap
import androidx.core.graphics.withScale
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * The line of light for Android 12 and earlier: one soft ribbon per colour. Together they are white,
 * and where the voice bends them apart they show.
 */
internal class WaveMesh(private val style: WaveStyle) {
    private val light = additivePaint()
    private val developing = developingPaint(style.page)

    // In dp, like everything below.
    private var width = 0f
    private var height = 0f
    private var columns = 0
    private var points = FloatArray(0)
    private var colors = IntArray(0)
    private var indices = ShortArray(0)

    /** Where the colour before runs. */
    private var neighbour = FloatArray(0)

    /** Before Android 10 only a bitmap can take a mesh. */
    private var bitmap: Bitmap? = null
    private val bitmapCanvas = Canvas()

    fun draw(canvas: Canvas, width: Float, height: Float, density: Float, motion: WaveMotion) {
        if (width <= 0f || height <= 0f) return
        prepare(width / density, height / density)
        fill(motion, density)
        if (canvas.isHardwareAccelerated && Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            return drawThroughBitmap(canvas, width, height)
        }
        val layer = if (style.isDark) canvas.save() else canvas.saveLayer(0f, 0f, width, height, developing)
        canvas.clipRect(0f, 0f, width, height)
        canvas.scale(density, density)
        drawMesh(canvas)
        canvas.restoreToCount(layer)
    }

    private fun drawThroughBitmap(canvas: Canvas, width: Float, height: Float) {
        val across = max(1, (this.width * BITMAP_SCALE).toInt())
        val down = max(1, (this.height * BITMAP_SCALE).toInt())
        val picture = bitmap?.takeIf { it.width == across && it.height == down }
            ?: createBitmap(across, down).also {
                bitmap = it
                bitmapCanvas.setBitmap(it)
                bitmapCanvas.scale(BITMAP_SCALE, BITMAP_SCALE)
            }
        picture.eraseColor(0)
        drawMesh(bitmapCanvas)
        canvas.withScale(width / across, height / down) {
            drawBitmap(picture, 0f, 0f, if (style.isDark) light else developing)
        }
    }

    private fun drawMesh(canvas: Canvas) = canvas.drawVertices(
        Canvas.VertexMode.TRIANGLES,
        points.size,
        points,
        0,
        null,
        0,
        colors,
        0,
        indices,
        0,
        indices.size,
        light
    )

    private fun prepare(width: Float, height: Float) {
        this.height = height
        if (this.width == width) return
        this.width = width
        columns = (width / STEP).toInt() + 2
        neighbour = FloatArray(columns)
        points = FloatArray(RIBBONS * columns * ROWS * 2)
        colors = IntArray(RIBBONS * columns * ROWS)
        indices = ShortArray(RIBBONS * (columns - 1) * (ROWS - 1) * CORNERS.size)
        var next = 0
        for (ribbon in 0 until RIBBONS) {
            for (column in 0 until columns - 1) {
                for (row in 0 until ROWS - 1) {
                    val first = (ribbon * columns + column) * ROWS + row
                    for (corner in CORNERS) indices[next++] = (first + corner).toShort()
                }
            }
        }
    }

    private fun fill(motion: WaveMotion, density: Float) {
        val swing = style.swing * motion.open * 0.86f
        val line = style.line * (0.4f + 0.6f * motion.open)
        val sharp = 0.75f / density + 0.25f
        val glow = 6 + style.swing * motion.open * 0.12f
        for (band in 0 until BANDS) {
            ribbon(band, (band + 0.5f) / BANDS, 2f / BANDS, line, sharp, swing, motion)
        }
        val halo = 0.1f * min(1f, style.swing * motion.open / 20) / HALOS
        for (ribbon in 0 until HALOS) {
            ribbon(BANDS + ribbon, (ribbon + 0.5f) / HALOS, halo, 0f, glow * 1.8f, swing, motion)
        }
    }

    /**
     * Sets the corners of one ribbon.
     *
     * @param part its colour, from 0 (warm) to 1 (cool)
     * @param half of its width
     * @param sharp how soft its edge is at least
     */
    private fun ribbon(
        index: Int,
        part: Float,
        strength: Float,
        half: Float,
        sharp: Float,
        swing: Float,
        motion: WaveMotion
    ) {
        val unit = style.unit(width)
        val turn = part - 0.5f
        val solid = tint(part, strength)
        val color = solid and 0xFFFFFF
        var y = middle(0f, unit, turn, swing, motion)
        var before = y
        for (column in 0 until columns) {
            val x = column * STEP
            val next = middle(x + STEP, unit, turn, swing, motion)
            val slope = (next - before) / (if (column == 0) STEP else 2 * STEP)
            val upright = 1 / sqrt(1 + slope * slope)
            // Wide enough to meet the neighbour, or the colours would show as separate threads.
            val apart = if (index == 0 || index == BANDS) 0f else abs(y - neighbour[column]) * upright
            val soft = max(sharp, apart * 1.3f)
            neighbour[column] = y
            val outer = half + soft
            val inner = max(0f, half - soft)
            // A ribbon softer than it is wide never gets as solid as the others.
            val peak = if (half == 0f || soft <= half) 1f else smooth(0f, 1f, outer / (2 * soft))
            val alpha = ((solid ushr 24) * peak * visibility(x, motion.open)).toInt() shl 24
            val point = (index * columns + column) * ROWS
            for (row in 0 until ROWS) {
                val away = when (row) {
                    0 -> -outer
                    1 -> -inner
                    2 -> inner
                    else -> outer
                }
                points[2 * (point + row)] = x - slope * upright * away
                points[2 * (point + row) + 1] = height / 2 + y + upright * away
                colors[point + row] = if (row == 1 || row == 2) alpha or color else color
            }
            before = y
            y = next
        }
    }

    private fun middle(x: Float, unit: Float, turn: Float, swing: Float, motion: WaveMotion): Float {
        val d = (x - width * 0.46f) / unit
        val split = smooth(-0.55f, 0.5f, d)
        val slow = d * 6.6f - motion.slowPhase + (d * 2.772f + 1.5f) * split * turn
        val fast = d * 11.3f + 1.3f - motion.fastPhase + (d * 3.39f + 1) * split * turn
        val envelope = exp(-(abs(d) / 0.95f).pow(2.4f))
        return swing * envelope * loudness(motion.loudness, 0.32f + d * 0.3f) * (sin(slow) + 0.34f * sin(fast))
    }

    private fun loudness(knots: FloatArray, seconds: Float): Float {
        val part = (seconds - WaveMotion.FIRST) / (WaveMotion.LAST - WaveMotion.FIRST)
        val place = part.coerceIn(0f, 1f) * (knots.size - 1)
        val index = min(place.toInt(), knots.size - 2)
        return knots[index] + (knots[index + 1] - knots[index]) * (place - index)
    }

    /** The line opens from the middle. */
    private fun visibility(x: Float, open: Float): Float {
        val half = width / 2
        val shown = half * min(1f, open * 1.6f)
        var visible = min(1f, open * 3)
        if (shown < half - 0.5f) visible *= 1 - smooth(shown - 60, shown, abs(x - half))
        if (style.fade > 0) visible *= smooth(0f, style.fade, x) * smooth(0f, style.fade, width - x)
        return visible
    }

    private companion object {
        const val BANDS = 24
        const val HALOS = 4
        const val RIBBONS = BANDS + HALOS

        /** Corners across a ribbon. */
        const val ROWS = 4

        /** From one corner to the next along a ribbon. */
        const val STEP = 3f
        const val BITMAP_SCALE = 1.5f

        /** Two triangles between the corners of two columns. */
        val CORNERS = intArrayOf(0, 1, ROWS, 1, ROWS, ROWS + 1)
    }
}
