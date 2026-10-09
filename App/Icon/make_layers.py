"""Extracts the cactus line art from the source image into the app icon's layers.

Usage (from App/Icon):
    uv run --no-project --with pillow python3 make_layers.py source.jpeg ../Katus/AppIcon.icon/Assets

Writes cactus-light.png and cactus-dark.png as 2048 px canvases (1024 pt at 2x, placed with
scale 0.5 in icon.json). The background and the Liquid Glass look come from AppIcon.icon.
"""
import sys
from PIL import Image, ImageChops

source, out_dir = sys.argv[1], sys.argv[2]
CANVAS = 2048          # 1024 pt at 2x
GLYPH_HEIGHT = 1434    # 717 pt, about 70% of the icon

im = Image.open(source).convert("RGB")
lum = im.convert("L")
# Strokes are dark green (luminance ~45 to ~115); the embossed halo and background are above ~200.
alpha = lum.point(lambda v: 255 if v <= 130 else (0 if v >= 200 else int(255 * (200 - v) / 70)))
# The source's rounded square and its shadow are mid-gray too, so the crop follows the dark strokes only.
bbox = lum.point(lambda v: 255 if v < 120 else 0).getbbox()
pad = 16
bbox = (bbox[0] - pad, bbox[1] - pad, bbox[2] + pad, bbox[3] + pad)
mask = alpha.crop(bbox)
scale = GLYPH_HEIGHT / mask.height
mask = mask.resize((round(mask.width * scale), GLYPH_HEIGHT), Image.LANCZOS)

def gradient(size, top, bottom):
    w, h = size
    column = Image.new("RGB", (1, h))
    for y in range(h):
        t = y / (h - 1)
        column.putpixel((0, y), tuple(round(a + (b - a) * t) for a, b in zip(top, bottom)))
    return column.resize((w, h))

def layer(top, bottom, name):
    glyph = gradient(mask.size, top, bottom).convert("RGBA")
    glyph.putalpha(mask)
    canvas = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))
    canvas.paste(glyph, ((CANVAS - mask.width) // 2, (CANVAS - mask.height) // 2), glyph)
    canvas.save(f"{out_dir}/{name}")

layer((63, 143, 96), (13, 64, 40), "cactus-light.png")    # greens sampled from the source
layer((134, 214, 160), (70, 160, 108), "cactus-dark.png")  # lifted for dark backgrounds
print("glyph", mask.size, "from bbox", bbox)
