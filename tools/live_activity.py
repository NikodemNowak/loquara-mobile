"""Draws the wave of the iOS Live Activity, where no shader runs: `python tools/live_activity.py`.

The same light as `liveWave` in ios/Look/Light.metal, but every motion in it repeats after one loop.
Needs numpy and Pillow.
"""

import json
import shutil
from pathlib import Path

import numpy as np
from PIL import Image

ASSETS = Path(__file__).parent.parent / "ios/LoquaraWidget/Assets.xcassets"
# Turns of the two sines in one loop of 2.4 s, close to the speed in the app.
TURNS = (2, 3)
BANDS = 24


def smooth(low, high, x):
    part = np.clip((x - low) / (high - low), 0, 1)
    return part * part * (3 - 2 * part)


def tint(k):
    warm, middle, cool = map(np.array, ((1, 0.36, 0.12), (1, 0.93, 0.88), (0.16, 0.46, 1.0)))
    color = warm + (middle - warm) * k * 2 if k < 0.5 else middle + (cool - middle) * (k * 2 - 1)
    return color / np.array((0.79, 0.67, 0.72))


def voice(phase):
    """Loudness that repeats: two words and a breath."""
    turn = 2 * np.pi * phase
    return 0.66 + 0.2 * np.sin(turn) + 0.16 * np.sin(2 * turn + 0.9) + 0.07 * np.sin(5 * turn + 2)


def light(size, scale, phase, height, line, unit, fade, middle=0.42, loud=voice):
    """One frame of `size` points at `phase` (0 to 1) of the loop."""
    width, tall = size
    y, x = np.mgrid[0 : tall * scale, 0 : width * scale]
    x, y = (x + 0.5) / scale, (y + 0.5) / scale - tall / 2
    d = (x - width * middle) / unit

    def swing(at):
        return height * 0.86 * np.exp(-((np.abs(at) / 0.95) ** 2.4)) * loud(phase - 0.13 * at)

    here = swing(d)
    bend = (swing(d + 0.01) - here) * 100
    split = smooth(-0.55, 0.5, d)
    opening = (smooth(-0.55, 0.5, d + 0.01) - split) * 100
    turned = split + d * opening
    first, second = (2 * np.pi * phase * turns for turns in TURNS)

    def wave(c):
        a = d * 6.6 - first + c * split * (d * 2.772 + 1.5)
        b = d * 11.3 - second + 1.3 + c * split * (d * 3.39 + 1)
        slope = np.cos(a) * (6.6 + c * (2.772 * turned + 1.5 * opening))
        slope = slope + 0.34 * np.cos(b) * (11.3 + c * (3.39 * turned + opening))
        return np.sin(a) + 0.34 * np.sin(b), slope

    glow = 4 + height * 0.12
    halo = 0.12 * smooth(0, glow * 2, tall / 2 - np.abs(y))
    total = np.zeros(x.shape + (3,))
    previous = here * wave(-0.5 - 0.5 / BANDS)[0]
    for index in range(BANDS):
        value, slope = wave((index + 0.5) / BANDS - 0.5)
        centre = here * value
        upright = 1 / np.sqrt(1 + ((here * slope + bend * value) / unit) ** 2)
        away = np.abs(y - centre) * upright
        soft = np.maximum(0.75 / scale + 0.25, np.abs(centre - previous) * upright * 1.3)
        previous = centre
        body = 2 * (1 - smooth(line - soft, line + soft, away)) + halo * np.exp(-away / glow)
        total += tint((index + 0.5) / BANDS) * body[..., None]
    total /= BANDS
    if fade:
        total *= (smooth(0, fade, x) * smooth(0, fade, width - x))[..., None]
    return np.clip(total, 0, 1)


def picture(shine):
    """Light has no black, only less of itself."""
    alpha = shine.max(-1, keepdims=True)
    color = shine / np.maximum(alpha, 1e-4)
    return Image.fromarray((np.concatenate([color, alpha], -1) * 255).round().astype(np.uint8))


def save(name, image, scale):
    folder = ASSETS / f"{name}.imageset"
    folder.mkdir(parents=True)
    image.save(folder / f"{name}.png", optimize=True)
    slots = [{"idiom": "universal", "scale": f"{n}x"} for n in (1, 2, 3)]
    slots[scale - 1]["filename"] = f"{name}.png"
    contents = {
        "images": slots,
        "info": {"author": "xcode", "version": 1},
        # A quarter of the memory of plain pixels, for all the frames together.
        "properties": {"compression-type": "gpu-optimized-best"},
    }
    (folder / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n", newline="\n")


def main():
    for old in [*ASSETS.glob("wave-*.imageset"), *ASSETS.glob("spark-*.imageset"), *ASSETS.glob("logo.imageset")]:
        shutil.rmtree(old)
    # One pixel a point is enough for light, and all the frames together have to stay small.
    strip = dict(size=(380, 54), scale=1, height=22.5, line=1.9, unit=182, fade=0, middle=0.49)
    spark = dict(size=(36, 22), scale=3, height=7.6, line=1.0, unit=19, fade=3)
    for name, look, count in (("wave", strip, 40), ("spark", spark, 32)):
        for frame in range(count):
            save(f"{name}-{frame}", picture(light(phase=(frame + 0.5) / count, **look)), look["scale"])
        save(f"{name}-flat", picture(light(phase=0, loud=lambda phase: 0.06 + 0 * phase, **look)), look["scale"])
    logo = Image.open(ASSETS.parent.parent / "Loquara/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png")
    save("logo", logo.convert("RGB").resize((108, 108), Image.LANCZOS), 3)


if __name__ == "__main__":
    main()
