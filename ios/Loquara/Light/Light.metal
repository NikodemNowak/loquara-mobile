#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// White light goes in, a voice bends it, a spectrum comes out.

/// Colour at `k` from 0 (warm) to 1 (cool). The whole range adds up to white.
static half3 tint(half k) {
    const half3 warm(1.0h, 0.36h, 0.12h), middle(1.0h, 0.93h, 0.88h), cool(0.16h, 0.46h, 1.0h);
    half3 color = k < 0.5h ? mix(warm, middle, k * 2.0h) : mix(middle, cool, k * 2.0h - 1.0h);
    return color / half3(0.79h, 0.67h, 0.72h);
}

/// Light shines on a dark page. A light page loses the same light instead, so white turns black.
static half4 onPage(half3 light, half4 page) {
    light = saturate(light);
    half alpha = max3(light.r, light.g, light.b);
    return half4(page.g < 0.5h ? light : max(page.rgb * alpha - light, half3(0.0h)), alpha);
}

/// Loudness `position` seconds ago, from the newest of `count` values to the oldest, one second back.
static float loudness(device const float *levels, int count, float position) {
    float place = saturate(position) * float(count - 1);
    int index = int(place);
    return mix(levels[index], levels[min(index + 1, count - 1)], place - float(index));
}

/// The live line: a voice comes in white from the left and opens into its colours on the right.
/// `extent`: how far a loud voice swings, half the thickness of the line.
/// `reach`: length of the wave as a part of the width, and at most in points.
[[stitchable]] half4 liveWave(
    float2 position, half4 color, float4 bounds, float time, float open, float2 extent, float2 reach,
    float scale, half4 page, device const float *levels, int count
) {
    if (open < 0.004) return half4(0.0h);
    const int bands = 24;
    float height = extent.x * open, line = max(1.0, extent.y * mix(0.4, 1.0, open));
    float x = position.x - bounds.x, y = position.y - bounds.y - bounds.w * 0.5;
    float unit = min(bounds.z * reach.x, reach.y), d = (x - bounds.z * 0.46) / unit;

    // How far the voice swings here, and a little further right.
    float2 at = float2(d, d + 0.01);
    float2 envelope = exp(-pow(abs(at) / 0.95, float2(2.4)));
    float2 loud = float2(loudness(levels, count, 0.32 + at.x * 0.3), loudness(levels, count, 0.32 + at.y * 0.3));
    float2 swings = height * 0.86 * envelope * loud;
    float swing = swings.x, swingSlope = (swings.y - swings.x) * 100.0;
    float glow = 6.0 + height * 0.12;
    if (abs(y) > swing * 1.34 + line + glow * 5.0) return half4(0.0h);

    float2 split = smoothstep(float2(-0.55), float2(0.5), at);
    float s = split.x, turn = s + d * (split.y - split.x) * 100.0, opening = (split.y - split.x) * 100.0;
    // Both sines depend on the colour linearly, so each next colour only turns them by the same angle.
    float2 phase = float2(d * 6.6 - time * 5.2, d * 11.3 - time * 7.1 + 1.3);
    float2 perColor = float2(d * 2.772 * s + 1.5 * s, d * 3.39 * s + s);
    float2 slope = float2(6.6, 11.3), slopePerColor = float2(2.772 * turn + 1.5 * opening, 3.39 * turn + opening);
    float band = 1.0 / float(bands), c = -0.5 - 0.5 * band;
    float2 sine = sin(phase + perColor * c), cosine = cos(phase + perColor * c);
    float2 turnSine = sin(perColor * band), turnCosine = cos(perColor * band);

    half3 light = half3(0.0h);
    float previous = swing * (sine.x + 0.34 * sine.y), sharp = 0.75 / scale + 0.25;
    // The halo ends before the view does, or its edge would show.
    float rim = bounds.w * 0.5 - abs(y);
    half halo = 0.1h * half(min(1.0, height / 20.0) * smoothstep(0.0, glow * 2.0, rim));
    for (int i = 0; i < bands; i++) {
        c += band;
        float2 next = sine * turnCosine + cosine * turnSine;
        cosine = cosine * turnCosine - sine * turnSine;
        sine = next;
        float wave = sine.x + 0.34 * sine.y, middle = swing * wave;
        float2 steep = cosine * (slope + slopePerColor * c);
        float gradient = (swing * (steep.x + 0.34 * steep.y) + swingSlope * wave) / unit;
        float upright = rsqrt(1.0 + gradient * gradient), away = abs(y - middle) * upright;
        // Wide enough to meet the neighbour, or the colours would show as separate threads.
        float soft = max(sharp, abs(middle - previous) * upright * 1.3);
        previous = middle;
        half body = half(1.0 - smoothstep(line - soft, line + soft, away)) * 2.0h;
        light += tint((half(i) + 0.5h) * half(band)) * (body + halo * half(exp(-away / glow)));
    }
    light *= half(band);

    float half_ = bounds.z * 0.5, shown = half_ * min(1.0, open * 1.6), edge = abs(x - half_);
    float ends = open < 1.0 ? 1.0 - smoothstep(shown - 60.0, shown, edge * step(shown, half_ - 0.5)) : 1.0;
    return onPage(light * half(ends * min(1.0, open * 3.0)), page);
}

/// A row of letters that arrives from the left. Each is sharp at once and trails split light below it.
/// `inset`: where the row begins in the layer. `sweep`: seconds the arrival takes for a point.
[[stitchable]] half4 spectrumText(
    float2 position, SwiftUI::Layer layer, float time, float em, float inset, float sweep, float end,
    float scale, half4 ink, half4 page
) {
    float x = position.x - inset, age = time - max(0.0, x) * sweep;
    if (time - max(0.0, x - em * 0.3) * sweep <= 0.0) return half4(0.0h);
    half letter = layer.sample(position).a;

    half3 trail = half3(0.0h);
    if (time - max(0.0, x + em * 0.6) * sweep < 0.62) {
        const int steps = 32;
        float2 pixel = floor(position * scale);
        // Hides the steps.
        float grain = fract(52.9829189 * fract(dot(pixel, float2(0.06711056, 0.00583715))));
        for (int i = 0; i < steps; i++) {
            float k = (float(i) + grain) / float(steps), side = 0.16 * sin(k * 3.0 + x / em * 0.5) - 0.42 * k;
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
            if (strength > 0.002) trail += tint(half(k)) * layer.sample(from).a * half(strength);
        }
        trail *= 2.5h / half(steps);
    }

    // Lit warm for a moment, then plain.
    half3 lit = mix(half3(1.0h, 0.84h, 0.68h), half3(1.0h), half(smoothstep(0.05, 0.4, age)));
    half4 arriving = onPage(mix(trail, lit, letter * half(smoothstep(0.0, 0.1, age))), page);
    return mix(arriving, half4(ink.rgb, 1.0h) * letter, half(smoothstep(end - 0.15, end, time)));
}

/// The light that leaves the bottom edge behind a finger: white at the finger, its colours open further back.
/// `head`: how far it has come. `state`: how high it has risen and how bright it is, from 0 to 1.
[[stitchable]] half4 edgeWave(
    float2 position, half4 color, float4 bounds, float time, float head, float2 state, float edge,
    float scale, half4 page, device const float *levels, int count
) {
    if (state.y < 0.004) return half4(0.0h);
    const int bands = 24;
    const float line = 4.5, glow = 11.0;
    float width = bounds.z, x = position.x - bounds.x;
    float above = bounds.y + bounds.w - edge - position.y;
    // Fades before the view ends.
    float shade = saturate(1.0 - (above + edge) / bounds.w);
    half3 light = half3(0.35h, 0.51h, 0.86h) * half(0.3 * shade * shade * min(1.0, head / width));

    // Here and a point further right, for the slope.
    float2 at = float2(x, x + 1.0) / width, back = head / width - at;
    if (back.x > 0.0 && above < 150.0) {
        float2 split = smoothstep(float2(0.0), float2(0.7), back);
        float2 risen = smoothstep(float2(0.0), float2(0.42), back) * state.x;
        float2 loud = float2(loudness(levels, count, back.x * 0.8), loudness(levels, count, back.y * 0.8));
        float2 base = risen * 64.0, swing = risen * 40.0 * (0.4 + 0.6 * loud);
        float band = 1.0 / float(bands), previous = 0.0;
        half3 sum = half3(0.0h);
        for (int i = -1; i < bands; i++) {
            float c = (float(i) + 0.5) * band - 0.5;
            float2 height = base + swing * (sin(at * 7.2 - time * 4.4 + c * split * 3.4)
                + 0.3 * sin(at * 12.0 - time * 6.1 + c * split * 4.2));
            float slope = height.y - height.x, upright = rsqrt(1.0 + slope * slope);
            float away = abs(above - height.x) * upright;
            float soft = max(0.75 / scale + 0.25, abs(height.x - previous) * upright * 1.3);
            previous = height.x;
            if (i < 0) continue;
            half body = half(1.0 - smoothstep(line - soft, line + soft, away)) * 2.0h;
            sum += tint((half(i) + 0.5h) * half(band)) * (body + 0.12h * half(exp(-away / glow)));
        }
        light += sum * half(band * smoothstep(0.0, 8.0, head - x));
    }
    return onPage(light * half(state.y), page);
}
