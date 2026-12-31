package io.loquara.mobile.ui.light

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffColorFilter
import android.graphics.Rect
import android.graphics.RectF
import androidx.compose.ui.graphics.toArgb
import io.loquara.mobile.ui.theme.Look
import kotlin.math.min
import kotlin.math.sin

/** Arriving letters and their light for Android 12 and earlier: tinted copies of narrow strips. */
internal class SpectrumStrips(private val look: Look) {
    private val ink = Paint(Paint.FILTER_BITMAP_FLAG).apply {
        colorFilter = PorterDuffColorFilter(look.text.toArgb(), PorterDuff.Mode.SRC_IN)
    }
    private val colors = Array(COLORS) { index ->
        additivePaint().apply {
            colorFilter = PorterDuffColorFilter(tint((index + 0.5f) / COLORS, 1f) or OPAQUE, PorterDuff.Mode.SRC_IN)
        }
    }
    private val developing = developingPaint(look.background)
    private val source = Rect()
    private val target = RectF()

    fun drawPlain(canvas: Canvas, piece: Piece, visible: Float) {
        ink.alpha = (visible * 255).toInt()
        canvas.drawBitmap(piece.letters, piece.left, piece.top, ink)
    }

    /** @param sweep seconds the arrival takes for a pixel */
    fun draw(canvas: Canvas, piece: Piece, age: Float, em: Float, sweep: Float) {
        val (width, height) = piece.letters.width to piece.letters.height
        val strip = (em * 0.25f).toInt().coerceAtLeast(1)
        canvas.save()
        canvas.translate(piece.left, piece.top)
        val layer = if (look.isDark) {
            canvas.save()
        } else {
            canvas.saveLayer(-em, 0f, width + em, height.toFloat(), developing)
        }
        for (left in 0 until width step strip) {
            val then = age - maxOf(0f, left + strip / 2f - em * Insets.SIDE) * sweep
            if (then <= 0 || then >= 0.62f) continue
            source.set(left, 0, min(width, left + strip), height)
            drawTrail(canvas, piece, then, em)
        }
        canvas.restoreToCount(layer)
        for (left in 0 until width step strip) {
            val then = age - maxOf(0f, left + strip / 2f - em * Insets.SIDE) * sweep
            if (then <= 0) continue
            source.set(left, 0, min(width, left + strip), height)
            target.set(source)
            ink.alpha = (smooth(0f, 0.1f, then) * 255).toInt()
            canvas.drawBitmap(piece.letters, source, target, ink)
        }
        canvas.restore()
    }

    private fun drawTrail(canvas: Canvas, piece: Piece, then: Float, em: Float) {
        val carried = smooth(0f, 0.14f, then) * (1 - 0.75f * smooth(0.1f, 0.6f, then)) * em
        val bright = smooth(0f, 0.12f, then) * (1 - smooth(0.16f, 0.62f, then)) * 2.5f / COLORS * LARGEST_TINT
        for (index in 0 until COLORS) {
            val k = (index + 0.5f) / COLORS
            val side = 0.16f * sin(k * 3 + (source.left / em - Insets.SIDE) * 0.5f) - 0.42f * k
            target.set(source)
            target.offset(carried * side, carried * 1.05f * k)
            val paint = colors[index]
            paint.alpha = (bright * smooth(0.02f, 0.3f, k) * (1 - k * k * 0.6f) * 255).toInt().coerceAtMost(255)
            canvas.drawBitmap(piece.letters, source, target, paint)
        }
    }

    private companion object {
        const val COLORS = 14
        const val OPAQUE = 0xFF shl 24
    }
}
