#!/usr/bin/env python3
"""Generate the WiCAN Auto-Key app icon for Android and iOS.

The mark is a car key with its bow sending proximity arcs: a key you
never take out of your pocket. White key + Tesla-blue arcs (AppColors.link)
on the app's graphite-to-black canvas (AppColors.surfaceHigh -> canvas).

Everything is drawn with Pillow (supersampled, then downscaled), so the
icon can be rebuilt anywhere without design tools:

    python3 tools/gen_app_icons.py            # write all icon files
    python3 tools/gen_app_icons.py --preview out.png   # one sheet to look at

Writes:
  Android  res/mipmap-*/ic_launcher.png + ic_launcher_round.png (legacy, < API 26)
           res/mipmap-*/ic_launcher_foreground.png / _background.png / _monochrome.png
           res/mipmap-anydpi-v26/ic_launcher.xml + ic_launcher_round.xml
           (adaptive icon; monochrome layer = Android 13+ themed icon)
  iOS      Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-*.png (opaque, no alpha)
  Splash   the mark alone on black (AppColors.canvas), matching the icon:
           Android res/drawable-*/splash_mark.png (used by launch_background.xml,
           Android < 12; Android 12+ shows ic_launcher_foreground on black, see
           values-v31/styles.xml) and iOS LaunchImage.imageset (LaunchScreen.storyboard)
  Status   Android res/drawable-*/ic_stat_wican.png: white silhouette for the
           status bar (walk-up guard + 12 V notifications)
  In-app   flutter_app/assets/branding/app_icon.png (+ 2.0x/3.0x): AppLogo widget
"""

from __future__ import annotations

import argparse
import json
import math
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "flutter_app"
RES = APP / "android/app/src/main/res"
IOS_SET = APP / "ios/Runner/Assets.xcassets/AppIcon.appiconset"

TOP = (0x26, 0x29, 0x30)      # a touch lighter than AppColors.surfaceHigh
BOTTOM = (0x00, 0x00, 0x00)   # AppColors.canvas
KEY = (0xF5, 0xF5, 0xF7)      # AppColors.textPrimary
LINK = (0x3E, 0x9B, 0xFF)     # AppColors.link

SS = 4  # supersampling factor
FILL = 0.70  # share of the icon the mark spans (its longer side)


# --------------------------------------------------------------------------
# Drawing (all geometry on a 1024 grid, scaled by `s`)
# --------------------------------------------------------------------------

def _background(size: int) -> Image.Image:
    """Vertical graphite-to-black gradient with a soft blue glow."""
    img = Image.new("RGB", (size, size))
    px = img.load()
    for y in range(size):
        t = y / max(1, size - 1)
        t = t * t * (3 - 2 * t)
        c = tuple(round(TOP[i] + (BOTTOM[i] - TOP[i]) * t) for i in range(3))
        for x in range(size):
            px[x, y] = c
    glow = Image.new("L", (size, size), 0)
    d = ImageDraw.Draw(glow)
    r = size * 0.36
    cx, cy = size * 0.58, size * 0.40
    d.ellipse((cx - r, cy - r, cx + r, cy + r), fill=70)
    glow = glow.filter(ImageFilter.GaussianBlur(size * 0.12))
    blue = Image.new("RGB", (size, size), LINK)
    return Image.composite(blue, img, glow)


def _key_layer(big: int, color) -> Image.Image:
    """Upright key (bow on top, teeth bottom-right) on a transparent layer."""
    s = big / 1024
    layer = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    fill = tuple(color) + (255,)
    cx = 512
    bow_y, bow_r, hole_r = 330, 150, 72
    shaft_w, shaft_top, shaft_bot = 76, 440, 860
    # bow (ring)
    d.ellipse(((cx - bow_r) * s, (bow_y - bow_r) * s,
               (cx + bow_r) * s, (bow_y + bow_r) * s), fill=fill)
    d.ellipse(((cx - hole_r) * s, (bow_y - hole_r) * s,
               (cx + hole_r) * s, (bow_y + hole_r) * s), fill=(0, 0, 0, 0))
    # shaft with rounded tip
    d.rounded_rectangle(((cx - shaft_w / 2) * s, shaft_top * s,
                         (cx + shaft_w / 2) * s, shaft_bot * s),
                        radius=shaft_w / 2 * s, fill=fill)
    # teeth
    x0 = cx + shaft_w / 2 - 10
    d.rounded_rectangle((x0 * s, 700 * s, (x0 + 92) * s, 752 * s),
                        radius=12 * s, fill=fill)
    d.rounded_rectangle((x0 * s, 784 * s, (x0 + 62) * s, 832 * s),
                        radius=12 * s, fill=fill)
    return layer, (cx, bow_y)


def _mark(size: int, mono: bool = False) -> Image.Image:
    """Key + proximity arcs, centred, transparent background."""
    big = size * SS
    s = big / 1024
    key, (bx, by) = _key_layer(big, (255, 255, 255) if mono else KEY)
    tilt = 40  # degrees clockwise: bow to the upper right
    key = key.rotate(-tilt, resample=Image.BICUBIC, center=(512 * s, 512 * s))
    # where the bow centre landed after rotating about the canvas centre
    a = math.radians(tilt)
    dx, dy = bx - 512, by - 512
    rbx = 512 + dx * math.cos(a) - dy * math.sin(a)
    rby = 512 + dx * math.sin(a) + dy * math.cos(a)

    out = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    shift = (0, 0)
    out.alpha_composite(key, (round(shift[0]), round(shift[1])))
    cxp, cyp = (rbx * s + shift[0], rby * s + shift[1])

    d = ImageDraw.Draw(out)
    direction = -90 + tilt  # PIL degrees: 0 = 3 o'clock, clockwise
    for i, (r, w, alpha) in enumerate(((228, 40, 255), (310, 40, 190))):
        col = (255, 255, 255, alpha) if mono else LINK + (alpha,)
        span = 38 - i * 4
        box = (cxp - r * s, cyp - r * s, cxp + r * s, cyp + r * s)
        d.arc(box, direction - span, direction + span, fill=col, width=round(w * s))
        # round caps
        for ang in (direction - span, direction + span):
            t = math.radians(ang)
            rr = (r - w / 2) * s
            ex, ey = cxp + rr * math.cos(t), cyp + rr * math.sin(t)
            cap = w / 2 * s
            d.ellipse((ex - cap, ey - cap, ex + cap, ey + cap), fill=col)
    # fit the drawn shapes into FILL of the canvas, optically centred
    bbox = out.getchannel("A").getbbox()
    crop = out.crop(bbox)
    scale = FILL * big / max(crop.size)
    crop = crop.resize((round(crop.width * scale), round(crop.height * scale)), Image.LANCZOS)
    framed = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    framed.alpha_composite(crop, ((big - crop.width) // 2, (big - crop.height) // 2))
    return framed.resize((size, size), Image.LANCZOS)


def full_icon(size: int, rounded: float | None = None, circle: bool = False) -> Image.Image:
    """Background + mark. `rounded` = corner radius fraction (legacy Android)."""
    big = size * SS
    img = _background(big).convert("RGBA")
    mark = _mark(size).resize((big, big), Image.LANCZOS)
    img.alpha_composite(mark)
    if rounded is not None or circle:
        mask = Image.new("L", (big, big), 0)
        md = ImageDraw.Draw(mask)
        pad = big * 0.04  # legacy launcher icons keep a small margin
        box = (pad, pad, big - pad, big - pad)
        if circle:
            md.ellipse(box, fill=255)
        else:
            md.rounded_rectangle(box, radius=big * rounded, fill=255)
        img.putalpha(mask)
    return img.resize((size, size), Image.LANCZOS)


def adaptive_foreground(size: int, mono: bool = False) -> Image.Image:
    """108dp layer; the mark must stay inside the 66dp safe circle."""
    layer = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    inner = round(size * 0.44 / FILL)  # mark spans ~48dp of 108dp, inside the 66dp circle
    mark = _mark(inner, mono=mono)
    off = (size - inner) // 2
    layer.alpha_composite(mark, (off, off))
    return layer


# --------------------------------------------------------------------------
# Writers
# --------------------------------------------------------------------------

ANDROID_DENSITIES = {"mdpi": 1, "hdpi": 1.5, "xhdpi": 2, "xxhdpi": 3, "xxxhdpi": 4}

ADAPTIVE_XML = """<?xml version="1.0" encoding="utf-8"?>
<!-- Generated by tools/gen_app_icons.py -->
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@mipmap/ic_launcher_background" />
    <foreground android:drawable="@mipmap/ic_launcher_foreground" />
    <monochrome android:drawable="@mipmap/ic_launcher_monochrome" />
</adaptive-icon>
"""


def write_android() -> None:
    for name, f in ANDROID_DENSITIES.items():
        folder = RES / f"mipmap-{name}"
        folder.mkdir(parents=True, exist_ok=True)
        legacy = round(48 * f)
        layer = round(108 * f)
        full_icon(legacy, rounded=0.2).save(folder / "ic_launcher.png", optimize=True)
        full_icon(legacy, circle=True).save(folder / "ic_launcher_round.png", optimize=True)
        _background(layer).save(folder / "ic_launcher_background.png", optimize=True)
        adaptive_foreground(layer).save(folder / "ic_launcher_foreground.png", optimize=True)
        adaptive_foreground(layer, mono=True).save(folder / "ic_launcher_monochrome.png", optimize=True)
    anydpi = RES / "mipmap-anydpi-v26"
    anydpi.mkdir(parents=True, exist_ok=True)
    for fname in ("ic_launcher.xml", "ic_launcher_round.xml"):
        (anydpi / fname).write_text(ADAPTIVE_XML)


def write_ios() -> None:
    contents = json.loads((IOS_SET / "Contents.json").read_text())
    master = full_icon(1024).convert("RGB")  # App Store icon: opaque, no alpha
    for entry in contents["images"]:
        fname = entry.get("filename")
        if not fname:
            continue
        pt = float(entry["size"].split("x")[0])
        px = round(pt * int(entry["scale"].rstrip("x")))
        img = master if px == 1024 else full_icon(px).convert("RGB")
        img.save(IOS_SET / fname, optimize=True)


SPLASH_MARK_DP = 120  # size of the mark on the launch screen (dp / pt)


def write_splash() -> None:
    for name, f in ANDROID_DENSITIES.items():
        folder = RES / f"drawable-{name}"
        folder.mkdir(parents=True, exist_ok=True)
        _mark(round(SPLASH_MARK_DP * f)).save(folder / "splash_mark.png", optimize=True)
    launch = APP / "ios/Runner/Assets.xcassets/LaunchImage.imageset"
    for scale, fname in ((1, "LaunchImage.png"), (2, "LaunchImage@2x.png"), (3, "LaunchImage@3x.png")):
        _mark(SPLASH_MARK_DP * scale).save(launch / fname, optimize=True)


def write_status_and_branding() -> None:
    for name, f in ANDROID_DENSITIES.items():
        px = round(24 * f)  # status-bar icons are 24dp, artwork inside ~20dp
        layer = Image.new("RGBA", (px, px), (0, 0, 0, 0))
        inner = round(px * 0.84)
        layer.alpha_composite(_mark(inner, mono=True), ((px - inner) // 2, (px - inner) // 2))
        layer.save(RES / f"drawable-{name}" / "ic_stat_wican.png", optimize=True)
    brand = APP / "assets/branding"
    for scale, sub in ((1, ""), (2, "2.0x/"), (3, "3.0x/")):
        (brand / sub).mkdir(parents=True, exist_ok=True)
        full_icon(64 * scale, rounded=0.2).save(brand / sub / "app_icon.png", optimize=True)


def preview(path: Path) -> None:
    tiles = [
        full_icon(512).convert("RGB"),
        full_icon(512, rounded=0.22),
        full_icon(512, circle=True),
        adaptive_foreground(512, mono=True),
    ]
    sheet = Image.new("RGBA", (512 * 4 + 50 * 5, 612), (235, 236, 240, 255))
    for i, t in enumerate(tiles):
        if i == 3:  # themed icon look: tinted silhouette on a pale disc
            disc = Image.new("RGBA", (512, 512), (0, 0, 0, 0))
            ImageDraw.Draw(disc).ellipse((20, 20, 492, 492), fill=(210, 227, 252, 255))
            tint = Image.new("RGBA", (512, 512), (24, 60, 110, 255))
            tint.putalpha(t.getchannel("A"))
            disc.alpha_composite(tint)
            t = disc
        sheet.alpha_composite(t.convert("RGBA"), (50 + i * 562, 50))
    small = full_icon(96, rounded=0.22)
    sheet.alpha_composite(small, (2050, 520 - 30))
    sheet.alpha_composite(full_icon(48, rounded=0.22), (1960, 540 - 30))
    sheet.convert("RGB").save(path)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--preview", type=Path, help="write a preview sheet only")
    args = ap.parse_args()
    if args.preview:
        preview(args.preview)
        print(f"preview -> {args.preview}")
        return
    write_android()
    write_ios()
    write_splash()
    write_status_and_branding()
    print("Android + iOS app icons, launch screens, status-bar and in-app logo written")


if __name__ == "__main__":
    main()
