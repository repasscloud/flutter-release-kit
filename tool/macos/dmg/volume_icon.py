"""Makes the DMG's disk icon: the frk tag, centred on a square canvas, at
every size an .icns needs.

    python3 tool/macos/dmg/volume_icon.py <out.iconset>

release-macos-binary.sh turns the iconset into an .icns with iconutil.
"""

import sys
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[3]
TAG = ROOT / "assets/branding/frk-tag.png"


def main() -> None:
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    tag = Image.open(TAG).convert("RGBA")
    side = round(max(tag.size) * 1.12)  # a little clear space around the tag
    square = Image.new("RGBA", (side, side), (0, 0, 0, 0))
    square.paste(tag, ((side - tag.width) // 2, (side - tag.height) // 2), tag)
    for size in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            px = size * scale
            suffix = "" if scale == 1 else "@2x"
            square.resize((px, px), Image.LANCZOS).save(out / f"icon_{size}x{size}{suffix}.png")


if __name__ == "__main__":
    main()
