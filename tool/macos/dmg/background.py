"""Draws the frk DMG window's background: white, an arrow from frk to bin, a
hint, the version and the frk logo.

    python3 tool/macos/dmg/background.py <out-dir> <version>

Writes background.png (660 x 420) and background@2x.png (1320 x 840);
release-macos-binary.sh joins them into one TIFF so Retina screens get the
sharp one. Everything is drawn at 4x and scaled down, so edges stay smooth.
Positions must match icon_locations in settings.py. White, because Finder
draws icon labels dark on any background picture, even in Dark Mode.
Colours are from doc/branding.md.
"""

import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[3]
LOGO = ROOT / "assets/branding/frk-logo.png"
FONT = "/System/Library/Fonts/SFNS.ttf"

WIDTH, HEIGHT = 660, 420  # the window's content, in points
FRK_X, BIN_X, ICON_Y = 170, 490, 160  # icon centres; see settings.py
SCALE = 4  # drawn at 4x, saved at 1x and 2x

BACKGROUND = (255, 255, 255)
HINT = (60, 62, 84)
FAINT = (140, 142, 160)
MINT, NAVY = (0, 237, 191), (9, 12, 48)


def font(size: float, weight: str) -> ImageFont.FreeTypeFont:
    f = ImageFont.truetype(FONT, round(size * SCALE))
    f.set_variation_by_name(weight)
    return f


def blend(t: float) -> tuple[int, int, int]:
    return tuple(round(a + (b - a) * t) for a, b in zip(MINT, NAVY))


def arrow(img: Image.Image) -> None:
    """A rounded shaft and head between the icons, mint fading to navy."""
    s = SCALE
    left, right, y = (FRK_X + 92) * s, (BIN_X - 92) * s, ICON_Y * s
    thick, head = 7 * s, 20 * s
    mask = Image.new("L", img.size)
    draw = ImageDraw.Draw(mask)
    draw.rounded_rectangle(
        (left, y - thick / 2, right - head * 0.6, y + thick / 2), radius=thick / 2, fill=255
    )
    draw.polygon([(right - head, y - head * 0.8), (right, y), (right - head, y + head * 0.8)], fill=255)
    paint = Image.new("RGB", img.size)
    px = ImageDraw.Draw(paint)
    for x in range(left, right + 1):
        px.line([(x, 0), (x, img.height)], fill=blend((x - left) / (right - left)))
    img.paste(paint, mask=mask)


def text(img: Image.Image, y: float, words: str, size: float, colour, weight: str) -> None:
    draw = ImageDraw.Draw(img)
    draw.text((WIDTH * SCALE / 2, y * SCALE), words, font=font(size, weight), fill=colour, anchor="mm")


def logo(img: Image.Image) -> None:
    mark = Image.open(LOGO).convert("RGBA")
    w = 120 * SCALE  # points wide
    mark = mark.resize((w, round(mark.height * w / mark.width)), Image.LANCZOS)
    img.paste(mark, ((img.width - mark.width) // 2, 362 * SCALE - mark.height // 2), mark)


def main() -> None:
    out, version = Path(sys.argv[1]), sys.argv[2]
    img = Image.new("RGB", (WIDTH * SCALE, HEIGHT * SCALE), BACKGROUND)
    arrow(img)
    text(img, 272, "Drag frk to bin to install it in /usr/local/bin", 13, HINT, "Regular")
    text(img, 294, "Then run  frk --help  in Terminal", 12, HINT, "Regular")
    text(img, 318, f"Version {version}", 11, FAINT, "Regular")
    logo(img)
    for factor, name in ((1, "background.png"), (2, "background@2x.png")):
        img.resize((WIDTH * factor, HEIGHT * factor), Image.LANCZOS).save(out / name, dpi=(72 * factor,) * 2)


if __name__ == "__main__":
    main()
