#!/usr/bin/env python3
"""Cut the Devian sprite strips into per-frame asset-catalog image sets.

Source: the processed strips Devya ships on devya.dev
(devya-solutions/public/sprites/devians/{idle,walk,jump}.png), which are
Foozle's "Cute Robot" pack (CC0) recoloured to silver/gray/white with the
horns removed. Each strip is one row of 21 frames, 160 px tall.

Output: boringNotch/Assets.xcassets/Devian/<clip>_<NN>.imageset with
@1x/@2x/@3x PNGs. Every frame is cropped to the same 78x96 px box (26x32 pt
at @3x), centred on the robot, so switching clips never shifts the
character. The @3x image is the untouched source crop; @2x and @1x are
downscaled with premultiplied alpha so edges stay clean on the black notch.

Two clips are derived here rather than drawn by hand:
  * sleep  - the idle frames with the glowing eyes closed into thin lids,
             used for blinking and for the sleepy state.
  * wave   - the source "jump" strip; in the notch it reads as a wave.

Usage: python3 scripts/devian/cut_sprites.py <path to sprites/devians> [<xcassets dir>]
Needs Pillow.
"""
from __future__ import annotations

import json
import os
import shutil
import sys

from PIL import Image

CLIPS = {
    # name in app: (source strip, source frame width, frame count)
    "idle": ("idle.png", 149, 21),
    "walk": ("walk.png", 154, 21),
    "wave": ("jump.png", 182, 21),
}
SRC_H = 160
CROP_W, CROP_H = 78, 96  # divisible by 3 -> exact 26x32 pt
CROP_TOP = 26  # content spans y 30...119 across all strips
CENTER_BIAS = -2  # robot body sits ~2 px left of each frame's centre
LID = (214, 220, 228)  # Devya silver (#D6DCE4)


def lum(p) -> float:
    return 0.299 * p[0] + 0.587 * p[1] + 0.114 * p[2]


def crop_frame(strip: Image.Image, index: int, frame_w: int) -> Image.Image:
    x_center = index * frame_w + frame_w // 2 + CENTER_BIAS
    x0 = x_center - CROP_W // 2
    box = (x0, CROP_TOP, x0 + CROP_W, CROP_TOP + CROP_H)
    frame = strip.crop((index * frame_w, 0, (index + 1) * frame_w, SRC_H))
    # Refuse to clip the character: everything opaque must fall inside the box.
    bbox = frame.getbbox()
    if bbox is not None:
        fx0, fy0 = box[0] - index * frame_w, box[1]
        fx1, fy1 = box[2] - index * frame_w, box[3]
        if bbox[0] < fx0 or bbox[1] < fy0 or bbox[2] > fx1 or bbox[3] > fy1:
            raise SystemExit(f"frame {index} content {bbox} exceeds crop {(fx0, fy0, fx1, fy1)}")
    return strip.crop(box)


def components(mask: set[tuple[int, int]]) -> list[set[tuple[int, int]]]:
    seen: set[tuple[int, int]] = set()
    groups = []
    for start in mask:
        if start in seen:
            continue
        stack, group = [start], set()
        seen.add(start)
        while stack:
            x, y = stack.pop()
            group.add((x, y))
            for nx, ny in ((x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)):
                if (nx, ny) in mask and (nx, ny) not in seen:
                    seen.add((nx, ny))
                    stack.append((nx, ny))
        groups.append(group)
    return sorted(groups, key=len, reverse=True)


def close_eyes(frame: Image.Image) -> Image.Image:
    """Turn the two glowing eyes into thin silver lids on the dark visor."""
    img = frame.copy()
    px = img.load()
    w, h = img.size
    bbox = img.getbbox()
    head_bottom = bbox[1] + int((bbox[3] - bbox[1]) * 0.4)
    core = {
        (x, y)
        for y in range(bbox[1], head_bottom)
        for x in range(w)
        if px[x, y][3] > 200 and lum(px[x, y]) > 200
    }
    eyes = [g for g in components(core)[:2] if len(g) >= 6]
    if len(eyes) != 2:
        raise SystemExit(f"expected 2 eyes, found {len(eyes)}")
    for eye in eyes:
        x0 = min(x for x, _ in eye)
        x1 = max(x for x, _ in eye)
        y0 = min(y for _, y in eye)
        y1 = max(y for _, y in eye)
        # Visor colour: the dark pixels just outside the glow.
        ring = [
            px[x, y]
            for y in range(max(0, y0 - 6), min(h, y1 + 7))
            for x in range(max(0, x0 - 6), min(w, x1 + 7))
            if px[x, y][3] > 200 and lum(px[x, y]) < 80
        ]
        ring.sort(key=lum)
        visor = ring[len(ring) // 2] if ring else (40, 42, 46, 255)
        vl = lum(visor)
        # Paint out the glow and its halo.
        for y in range(max(0, y0 - 3), min(h, y1 + 4)):
            for x in range(max(0, x0 - 3), min(w, x1 + 4)):
                p = px[x, y]
                if p[3] > 0 and lum(p) > vl + 18:
                    px[x, y] = (visor[0], visor[1], visor[2], p[3])
        # Lid: a 2 px silver line a little below the eye's middle, soft edges.
        ly = y0 + round((y1 - y0) * 0.6)
        for x in range(x0, x1 + 1):
            for y, a in ((ly - 1, 0.35), (ly, 1.0), (ly + 1, 1.0), (ly + 2, 0.35)):
                if 0 <= y < h and px[x, y][3] > 0:
                    base = px[x, y]
                    px[x, y] = tuple(round(base[i] * (1 - a) + LID[i] * a) for i in range(3)) + (base[3],)
    return img


def scaled(img: Image.Image, factor: int) -> Image.Image:
    if factor == 3:
        return img
    size = (CROP_W * factor // 3, CROP_H * factor // 3)
    return img.convert("RGBa").resize(size, Image.LANCZOS).convert("RGBA")


def write_imageset(root: str, name: str, img: Image.Image) -> None:
    folder = os.path.join(root, f"{name}.imageset")
    os.makedirs(folder, exist_ok=True)
    images = []
    for factor in (1, 2, 3):
        filename = f"{name}@{factor}x.png"
        scaled(img, factor).save(os.path.join(folder, filename), optimize=True)
        images.append({"filename": filename, "idiom": "universal", "scale": f"{factor}x"})
    contents = {"images": images, "info": {"author": "xcode", "version": 1}}
    with open(os.path.join(folder, "Contents.json"), "w") as f:
        json.dump(contents, f, indent=2)
        f.write("\n")


def main() -> None:
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    src = sys.argv[1]
    here = os.path.dirname(os.path.abspath(__file__))
    xcassets = sys.argv[2] if len(sys.argv) > 2 else os.path.join(here, "..", "..", "boringNotch", "Assets.xcassets")
    root = os.path.join(xcassets, "Devian")
    if os.path.isdir(root):
        shutil.rmtree(root)
    os.makedirs(root)
    with open(os.path.join(root, "Contents.json"), "w") as f:
        json.dump({"info": {"author": "xcode", "version": 1}, "properties": {"provides-namespace": True}}, f, indent=2)
        f.write("\n")

    for clip, (filename, frame_w, count) in CLIPS.items():
        strip = Image.open(os.path.join(src, filename)).convert("RGBA")
        if strip.size != (frame_w * count, SRC_H):
            raise SystemExit(f"{filename}: unexpected size {strip.size}")
        for i in range(count):
            frame = crop_frame(strip, i, frame_w)
            write_imageset(root, f"{clip}_{i:02d}", frame)
            if clip == "idle":
                write_imageset(root, f"sleep_{i:02d}", close_eyes(frame))
    print(f"wrote {root}")


if __name__ == "__main__":
    main()
