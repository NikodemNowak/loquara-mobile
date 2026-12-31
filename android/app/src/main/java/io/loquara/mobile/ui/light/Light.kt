package io.loquara.mobile.ui.light

import android.graphics.Color as AndroidColor
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.provider.Settings
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext

// White light goes in, a voice bends it, a spectrum comes out.

/** Shared by the shaders for Android 13 and later. The same as in ios/Loquara/Light/Light.metal. */
internal const val LIGHT_FUNCTIONS = """
uniform float3 page;

// Colour at k from 0 (warm) to 1 (cool). The whole range adds up to white.
half3 tint(float k) {
    const float3 warm = float3(1.0, 0.36, 0.12);
    const float3 middle = float3(1.0, 0.93, 0.88);
    const float3 cool = float3(0.16, 0.46, 1.0);
    float3 color = k < 0.5 ? mix(warm, middle, k * 2.0) : mix(middle, cool, k * 2.0 - 1.0);
    return half3(color / float3(0.79, 0.67, 0.72));
}

// Light shines on a dark page. A light page loses the same light instead, so white turns black.
half4 onPage(half3 color, float strength) {
    float3 light = clamp(float3(color), 0.0, 1.0) * strength;
    float alpha = max(light.r, max(light.g, light.b));
    return half4(half3(page.g < 0.5 ? light : max(page * alpha - light, float3(0.0))), half(alpha));
}
"""

/** The largest part of a colour in the tint, which becomes a part of its alpha. */
internal const val LARGEST_TINT = 1.39f

/** Colour at [part] from 0 (warm) to 1 (cool), with [strength] as its alpha. */
internal fun tint(part: Float, strength: Float): Int {
    val isWarm = part < 0.5f
    val share = if (isWarm) part * 2 else part * 2 - 1
    val red = if (isWarm) 1f else 1f - 0.84f * share
    val green = if (isWarm) 0.36f + 0.57f * share else 0.93f - 0.47f * share
    val blue = if (isWarm) 0.12f + 0.76f * share else 0.88f + 0.12f * share
    return AndroidColor.argb(
        toByte(strength * LARGEST_TINT),
        toByte(red / 0.79f / LARGEST_TINT),
        toByte(green / 0.67f / LARGEST_TINT),
        toByte(blue / 0.72f / LARGEST_TINT)
    )
}

private fun toByte(value: Float) = (value * 255 + 0.5f).toInt().coerceIn(0, 255)

/** Adds light to light. */
internal fun additivePaint() = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG).apply {
    color = AndroidColor.WHITE
    xfermode = PorterDuffXfermode(PorterDuff.Mode.ADD)
}

/** Puts light that was collected in a layer on a light page, which loses it. */
internal fun developingPaint(page: Color) = Paint(Paint.FILTER_BITMAP_FLAG).apply {
    colorFilter = ColorMatrixColorFilter(
        ColorMatrix(
            floatArrayOf(
                -1f, 0f, 0f, 0f, page.red * 255,
                0f, -1f, 0f, 0f, page.green * 255,
                0f, 0f, -1f, 0f, page.blue * 255,
                0f, 0f, 0f, 1f, 0f
            )
        )
    )
}

internal fun smooth(from: Float, to: Float, value: Float): Float {
    val part = ((value - from) / (to - from)).coerceIn(0f, 1f)
    return part * part * (3 - 2 * part)
}

/** Whether the user has switched animations off in the system. */
@Composable
fun isCalm(): Boolean {
    val resolver = LocalContext.current.contentResolver
    return remember { Settings.Global.getFloat(resolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f }
}
