package io.loquara.mobile.ui.light

import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RuntimeShader
import android.graphics.Shader
import android.os.Build
import androidx.annotation.RequiresApi
import androidx.core.graphics.withTranslation
import io.loquara.mobile.ui.theme.Look
import java.util.WeakHashMap

/** Arriving letters and their light, painted by the graphics processor. */
@RequiresApi(Build.VERSION_CODES.TIRAMISU)
internal class SpectrumShader(look: Look) {
    private val shader = RuntimeShader(LIGHT_FUNCTIONS + SPECTRUM)
    private val paint = Paint()
    private val pictures = WeakHashMap<Piece, BitmapShader>()

    init {
        shader.setFloatUniform("page", look.background.red, look.background.green, look.background.blue)
        shader.setFloatUniform("ink", look.text.red, look.text.green, look.text.blue)
    }

    /** @param sweep seconds the arrival takes for a pixel */
    fun draw(canvas: Canvas, piece: Piece, age: Float, em: Float, sweep: Float, end: Float) {
        val picture = pictures.getOrPut(piece) {
            BitmapShader(piece.letters, Shader.TileMode.DECAL, Shader.TileMode.DECAL)
        }
        shader.setInputShader("letters", picture)
        shader.setFloatUniform("time", age)
        shader.setFloatUniform("em", em)
        shader.setFloatUniform("inset", em * Insets.SIDE)
        shader.setFloatUniform("sweep", sweep)
        shader.setFloatUniform("end", end)
        paint.shader = shader
        canvas.withTranslation(piece.left, piece.top) {
            drawRect(0f, 0f, piece.letters.width.toFloat(), piece.letters.height.toFloat(), paint)
        }
    }

    private companion object {
        /** `spectrumText` of ios/Loquara/Light/Light.metal. */
        const val SPECTRUM = """
uniform shader letters;
uniform float3 ink;
uniform float time;
uniform float em;
uniform float inset;
uniform float sweep;
uniform float end;

half4 main(float2 position) {
    float x = position.x - inset;
    float age = time - max(0.0, x) * sweep;
    if (time - max(0.0, x - em * 0.3) * sweep <= 0.0) return half4(0.0);
    half letter = letters.eval(position).a;

    half3 trail = half3(0.0);
    if (time - max(0.0, x + em * 0.6) * sweep < 0.62) {
        const int steps = 32;
        // Hides the steps.
        float grain = fract(52.9829189 * fract(dot(floor(position), float2(0.06711056, 0.00583715))));
        for (int i = 0; i < steps; i++) {
            float k = (float(i) + grain) / 32.0;
            float side = 0.16 * sin(k * 3.0 + x / em * 0.5) - 0.42 * k;
            float2 from = position;
            float then = 0.0;
            // How far this colour has been carried from its letter. That depends on the letter, so ask twice.
            for (int n = 0; n < 2; n++) {
                then = time - max(0.0, from.x - inset) * sweep;
                float carried = smoothstep(0.0, 0.14, then) * (1.0 - 0.75 * smoothstep(0.10, 0.60, then));
                from = position - em * carried * float2(side, 1.05 * k);
            }
            then = time - max(0.0, from.x - inset) * sweep;
            float strength = smoothstep(0.0, 0.12, then) * (1.0 - smoothstep(0.16, 0.62, then))
                * smoothstep(0.02, 0.3, k) * (1.0 - k * k * 0.6);
            trail += tint(k) * letters.eval(from).a * half(strength);
        }
        trail *= half(2.5 / 32.0);
    }

    // Lit warm for a moment, then plain.
    half3 lit = mix(half3(1.0, 0.84, 0.68), half3(1.0), half(smoothstep(0.05, 0.4, age)));
    half4 arriving = onPage(mix(trail, lit, letter * half(smoothstep(0.0, 0.1, age))), 1.0);
    return mix(arriving, half4(half3(ink), 1.0) * letter, half(smoothstep(end - 0.15, end, time)));
}
"""
    }
}
