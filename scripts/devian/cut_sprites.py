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

Derived here rather than drawn by hand:
  * sleep  - the idle frames with the glowing eyes closed into thin lids,
             used for blinking, dozing and nights.
  * shades - the idle frames wearing sunglasses (Friday and weekend mood).
  * wave   - the source "jump" strip; in the notch it reads as a wave.
  * prop_keyboard, prop_lantern - small silver props Devian holds (a laptop
    keyboard for working hours, a fanous lantern for Ramadan nights).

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


def find_eyes(img: Image.Image) -> list[tuple[int, int, int, int]]:
    """Bounding boxes (x0, y0, x1, y1) of the two glowing eyes, biggest first."""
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
    return [
        (min(x for x, _ in e), min(y for _, y in e), max(x for x, _ in e), max(y for _, y in e))
        for e in eyes
    ]


def paint_out_glow(img: Image.Image, eye) -> None:
    """Replace an eye's glow and halo with the visor colour sampled around it now."""
    px = img.load()
    w, h = img.size
    x0, y0, x1, y1 = eye
    ring = [
        px[x, y]
        for y in range(max(0, y0 - 6), min(h, y1 + 7))
        for x in range(max(0, x0 - 6), min(w, x1 + 7))
        if px[x, y][3] > 200 and lum(px[x, y]) < 80
    ]
    ring.sort(key=lum)
    visor = ring[len(ring) // 2] if ring else (40, 42, 46, 255)
    vl = lum(visor)
    for y in range(max(0, y0 - 3), min(h, y1 + 4)):
        for x in range(max(0, x0 - 3), min(w, x1 + 4)):
            p = px[x, y]
            if p[3] > 0 and lum(p) > vl + 18:
                px[x, y] = (visor[0], visor[1], visor[2], p[3])


def blend(base, colour, a):
    return tuple(round(base[i] * (1 - a) + colour[i] * a) for i in range(3)) + (base[3],)


def close_eyes(frame: Image.Image) -> Image.Image:
    """Turn the two glowing eyes into thin silver lids on the dark visor."""
    img = frame.copy()
    px = img.load()
    w, h = img.size
    for eye in find_eyes(img):
        paint_out_glow(img, eye)
        x0, y0, x1, y1 = eye
        # Lid: a 2 px silver line a little below the eye's middle, soft edges.
        ly = y0 + round((y1 - y0) * 0.6)
        for x in range(x0, x1 + 1):
            for y, a in ((ly - 1, 0.35), (ly, 1.0), (ly + 1, 1.0), (ly + 2, 0.35)):
                if 0 <= y < h and px[x, y][3] > 0:
                    px[x, y] = blend(px[x, y], LID, a)
    return img


SHADES_LENS = (14, 15, 18)
SHADES_RIM = (150, 156, 166)
GLINT = (236, 240, 245)


def shades(frame: Image.Image) -> Image.Image:
    """Dark rounded lenses over the eyes, a bridge between them and a glint."""
    img = frame.copy()
    px = img.load()
    w, h = img.size
    eyes = sorted(find_eyes(img), key=lambda e: e[0])  # left, right
    lenses = []
    for eye in eyes:
        paint_out_glow(img, eye)
        x0, y0, x1, y1 = eye
        lenses.append((x0 - 2, y0 - 1, x1 + 2, y1 + 2))
    for (x0, y0, x1, y1) in lenses:
        for y in range(y0, y1 + 1):
            for x in range(x0, x1 + 1):
                if not (0 <= x < w and 0 <= y < h) or px[x, y][3] == 0:
                    continue
                corner = (x in (x0, x1)) and (y in (y0, y1))
                if corner:
                    continue  # rounded corners
                edge = x in (x0, x1) or y in (y0, y1)
                px[x, y] = blend(px[x, y], SHADES_RIM if edge else SHADES_LENS, 0.9 if edge else 1.0)
        # Glint on the upper left of each lens.
        for d in range(3):
            gx, gy = x0 + 2 + d, y0 + 3 - d
            if 0 <= gx < w and 0 <= gy < h and px[gx, gy][3] > 0:
                px[gx, gy] = blend(px[gx, gy], GLINT, 0.85)
    # Bridge between the lenses, along their top.
    (lx0, ly0, lx1, _), (rx0, _, _, _) = lenses
    for x in range(lx1 + 1, rx0):
        if 0 <= x < w and px[x, ly0 + 1][3] > 0:
            px[x, ly0 + 1] = blend(px[x, ly0 + 1], SHADES_RIM, 0.9)
    return img


# Props are drawn 4x larger than @3x and scaled down for smooth edges.
SUPER = 4
SILVER = (214, 220, 228, 255)
DARK = (22, 24, 28, 255)
KEY = (78, 83, 92, 255)


def draw_keyboard() -> Image.Image:
    """A tiny laptop keyboard, 14x5 pt."""
    from PIL import ImageDraw
    W, H = 42 * SUPER, 15 * SUPER
    img = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    s = SUPER
    d.rounded_rectangle((1 * s, 2 * s, W - 1 * s, H - 1 * s), radius=3 * s, fill=DARK, outline=SILVER, width=s)
    for row, y in enumerate((5, 9)):
        offset = 4 if row == 0 else 6
        for x in range(offset, 38, 5):
            d.rounded_rectangle((x * s, y * s, (x + 3) * s, (y + 2) * s), radius=s // 2, fill=KEY)
    d.rounded_rectangle((13 * s, 12 * s, 29 * s, 13 * s), radius=s // 2, fill=KEY)
    return img.convert("RGBa").resize((42, 15), Image.LANCZOS).convert("RGBA")


def draw_lantern() -> Image.Image:
    """A fanous: hanging ring, domed cap, glowing panelled body, base. 7x11 pt."""
    from PIL import ImageDraw, ImageFilter
    W, H = 21 * SUPER, 33 * SUPER
    s = SUPER
    img = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    glow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    gd.ellipse((3 * s, 10 * s, 18 * s, 27 * s), fill=(236, 240, 246, 150))
    glow = glow.filter(ImageFilter.GaussianBlur(3 * s))
    img.alpha_composite(glow)
    d = ImageDraw.Draw(img)
    d.ellipse((8 * s, 0, 13 * s, 4 * s), outline=SILVER, width=s)                     # ring
    d.polygon([(10.5 * s, 3 * s), (17 * s, 9 * s), (4 * s, 9 * s)], fill=SILVER)       # cap
    body = [(5 * s, 10 * s), (16 * s, 10 * s), (18 * s, 15 * s), (18 * s, 23 * s),
            (15 * s, 27 * s), (6 * s, 27 * s), (3 * s, 23 * s), (3 * s, 15 * s)]
    d.polygon(body, fill=(245, 247, 250, 235), outline=SILVER)
    for x in (7.5, 10.5, 13.5):                                                       # panel bars
        d.line((x * s, 10 * s, x * s, 27 * s), fill=(120, 126, 136, 255), width=s)
    d.line((3 * s, 18.5 * s, 18 * s, 18.5 * s), fill=(120, 126, 136, 255), width=s)
    d.polygon([(6 * s, 27 * s), (15 * s, 27 * s), (13 * s, 31 * s), (8 * s, 31 * s)], fill=SILVER)  # base
    return img.convert("RGBa").resize((21, 33), Image.LANCZOS).convert("RGBA")


def scaled(img: Image.Image, factor: int) -> Image.Image:
    if factor == 3:
        return img
    w, h = img.size
    if w % 3 or h % 3:
        raise SystemExit(f"@3x art must be divisible by 3, got {img.size}")
    size = (w * factor // 3, h * factor // 3)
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
                write_imageset(root, f"shades_{i:02d}", shades(frame))
    write_imageset(root, "prop_keyboard", draw_keyboard())
    write_imageset(root, "prop_lantern", draw_lantern())
    print(f"wrote {root}")


if __name__ == "__main__":
    main()
