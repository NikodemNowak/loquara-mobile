package io.loquara.mobile.ui.light

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RuntimeShader
import android.os.Build
import androidx.annotation.RequiresApi

/** The line of light, painted by the graphics processor. */
@RequiresApi(Build.VERSION_CODES.TIRAMISU)
internal class WaveShader(private val style: WaveStyle) {
    private val shader = RuntimeShader(LIGHT_FUNCTIONS + WAVE)
    private val paint = Paint()

    init {
        shader.setFloatUniform("page", style.page.red, style.page.green, style.page.blue)
        shader.setFloatUniform("extent", style.swing, style.line)
        shader.setFloatUniform("fade", style.fade)
    }

    fun draw(canvas: Canvas, width: Float, height: Float, density: Float, motion: WaveMotion) {
        shader.setFloatUniform("size", width / density, height / density)
        shader.setFloatUniform("unit", style.unit(width / density))
        shader.setFloatUniform("density", density)
        shader.setFloatUniform("open", motion.open)
        shader.setFloatUniform("phases", motion.slowPhase, motion.fastPhase)
        shader.setFloatUniform("knots", motion.loudness)
        paint.shader = shader
        canvas.drawRect(0f, 0f, width, height, paint)
    }

    private companion object {
        /** `liveWave` of ios/Loquara/Light/Light.metal. */
        const val WAVE = """
uniform float2 size;
uniform float2 extent;
uniform float2 phases;
uniform float unit;
uniform float fade;
uniform float density;
uniform float open;
uniform float4 knots[4];

float loudness(float seconds) {
    float place = clamp((seconds - 0.05) / 0.6, 0.0, 1.0) * 15.0;
    float4 near = float4(0.0, 1.0, 2.0, 3.0) - place;
    float sum = 0.0;
    for (int i = 0; i < 4; i++) {
        sum += dot(knots[i], clamp(1.0 - abs(near + float(i) * 4.0), 0.0, 1.0));
    }
    return sum;
}

half4 main(float2 position) {
    const int bands = 24;
    const float band = 1.0 / 24.0;
    float2 p = position / density;
    float height = extent.x * open;
    float line = extent.y * mix(0.4, 1.0, open);
    float x = p.x;
    float y = p.y - size.y * 0.5;
    float d = (x - size.x * 0.46) / unit;

    // How far the voice swings here, and a little further right.
    float2 at = float2(d, d + 0.01);
    float2 envelope = exp(-pow(abs(at) / 0.95, float2(2.4)));
    float2 swings = height * 0.86 * envelope * float2(loudness(0.32 + at.x * 0.3), loudness(0.32 + at.y * 0.3));
    float swing = swings.x;
    float swingSlope = (swings.y - swings.x) * 100.0;
    float glow = 6.0 + height * 0.12;
    if (abs(y) > swing * 1.34 + line + glow * 5.0) return half4(0.0);

    float2 split = smoothstep(float2(-0.55), float2(0.5), at);
    float s = split.x;
    float opening = (split.y - split.x) * 100.0;
    float turn = s + d * opening;
    // Both sines depend on the colour linearly, so each next colour only turns them by the same angle.
    float2 phase = float2(d * 6.6, d * 11.3 + 1.3) - phases;
    float2 perColor = float2(d * 2.772 * s + 1.5 * s, d * 3.39 * s + s);
    float2 slope = float2(6.6, 11.3);
    float2 slopePerColor = float2(2.772 * turn + 1.5 * opening, 3.39 * turn + opening);
    float c = -0.5 - 0.5 * band;
    float2 sine = sin(phase + perColor * c);
    float2 cosine = cos(phase + perColor * c);
    float2 turnSine = sin(perColor * band);
    float2 turnCosine = cos(perColor * band);

    half3 light = half3(0.0);
    float previous = swing * (sine.x + 0.34 * sine.y);
    float sharp = 0.75 / density + 0.25;
    // The halo ends before the view does, or its edge would show.
    float rim = size.y * 0.5 - abs(y);
    float halo = 0.1 * min(1.0, height / 20.0) * smoothstep(0.0, glow * 2.0, rim);
    for (int i = 0; i < bands; i++) {
        c += band;
        float2 next = sine * turnCosine + cosine * turnSine;
        cosine = cosine * turnCosine - sine * turnSine;
        sine = next;
        float wave = sine.x + 0.34 * sine.y;
        float middle = swing * wave;
        float2 steep = cosine * (slope + slopePerColor * c);
        float gradient = (swing * (steep.x + 0.34 * steep.y) + swingSlope * wave) / unit;
        float upright = inversesqrt(1.0 + gradient * gradient);
        float away = abs(y - middle) * upright;
        // Wide enough to meet the neighbour, or the colours would show as separate threads.
        float soft = max(sharp, abs(middle - previous) * upright * 1.3);
        previous = middle;
        float body = (1.0 - smoothstep(line - soft, line + soft, away)) * 2.0;
        light += tint((float(i) + 0.5) * band) * half(body + halo * exp(-away / glow));
    }
    light *= half(band);

    float middleX = size.x * 0.5;
    float shown = middleX * min(1.0, open * 1.6);
    float ends = min(1.0, open * 3.0);
    if (shown < middleX - 0.5) ends *= 1.0 - smoothstep(shown - 60.0, shown, abs(x - middleX));
    if (fade > 0.0) ends *= smoothstep(0.0, fade, x) * smoothstep(0.0, fade, size.x - x);
    return onPage(light, ends);
}
"""
    }
}
