#!/usr/bin/env python3
"""Puts the "2.0" badge on the Glass 2.0 icon and Top Shelf art.

Needs Pillow and the Inter font. Run once on the unbadged art of the current Glass:
    git checkout 9c08145 -- "OrivioTV/Assets.xcassets/App Icon & Top Shelf Image.brandassets"
    python3 scripts/badge-icons.py /path/to/Inter-Bold.otf
"""
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent.parent / "OrivioTV/Assets.xcassets/App Icon & Top Shelf Image.brandassets"
# File, then the badge's centre and height as shares of the picture's height,
# measured from its middle. The badge sits on the Back layer, inside the safe zone.
ICON = (0.50, 0.24, 0.27)
SHELF = (0.47, 0.20, 0.20)
ART = {
    "App Icon.imagestack/Back.imagestacklayer/Content.imageset/back": ICON,
    "App Icon - App Store.imagestack/Back.imagestacklayer/Content.imageset/back": ICON,
    "Top Shelf Image.imageset/topshelf": SHELF,
    "Top Shelf Image Wide.imageset/topshelf-wide": SHELF,
}
SMOOTH = 4  # drawn this much larger, then scaled down

for name, (right, down, tall) in ART.items():
    for scale in ("", "@2x"):
        path = ROOT / f"{name}{scale}.png"
        art = Image.open(path).convert("RGB")
        w, h = art.size
        high = round(h * tall)
        wide = round(high * 1.9)
        badge = Image.new("RGBA", (wide * SMOOTH, high * SMOOTH), (0, 0, 0, 0))
        draw = ImageDraw.Draw(badge)
        draw.rounded_rectangle((0, 0, badge.width - 1, badge.height - 1), badge.height // 2, fill=(255, 255, 255, 255))
        font = ImageFont.truetype(sys.argv[1], round(badge.height * 0.74))
        draw.text((badge.width / 2, badge.height / 2), "2.0", font=font, fill=(12, 20, 28, 255), anchor="mm")
        badge = badge.resize((wide, high), Image.LANCZOS)
        art.paste(badge, (round(w / 2 + h * right - wide / 2), round(h / 2 + h * down - high / 2)), badge)
        art.save(path, optimize=True)
        print(path.name, art.size)
