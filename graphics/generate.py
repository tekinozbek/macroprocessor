"""Generates the Macroprocessor art (requires Pillow): python graphics/generate.py
Only the thumbnail: python graphics/generate.py thumbnail [SOURCE]

All output is drawn from scratch. The vanilla arithmetic combinator is not copied: the mod
layers these PNGs on top of __base__ sprites (see prototypes/graphics.lua).

Outputs:
  entity/macroprocessor-display.png  30x22 hi-res (scale 0.5) ">_" panel in the style of the vanilla
                                     combinator displays (same bezel/grid/green); replaces the operator symbols
  icons/macroprocessor-overlay.png   64px + 32/16/8 mipmaps (120x64), layered on the vanilla icon
  icons/signal-{run,stop,reset}.png  control signal icons (120x64 with mipmaps)
  ../thumbnail.png                   288x288 mod portal thumbnail, scaled from ../thumbnail.webp
                                     (or SOURCE); skipped if the source is missing
"""
import os
import random
import sys
from PIL import Image, ImageDraw, ImageFilter

HERE = os.path.dirname(os.path.abspath(__file__))

LIT = (40, 200, 36)       # vanilla green display median
LIT_PEAK = (25, 248, 14)  # vanilla green display peak


def display(seed=1):
    """30x22 panel in the vanilla display style: faint bezel, grey grid with dark lines on a
    4x3 px lattice, and ">_" as soft round dots in the vanilla green (grid lines show through)."""
    rnd = random.Random(seed)
    img = Image.new("RGBA", (30, 22), (0, 0, 0, 0))
    px = img.load()
    dark_cols = {3, 7, 11, 15, 19, 23}
    dark_rows = {2, 5, 8, 10, 13, 16, 19}
    grid = {}
    for y in range(0, 21):
        for x in range(0, 29):
            if y == 0 and 1 <= x <= 27:
                px[x, y] = (132, 130, 128, 80 if x > 2 else 37)
            elif y == 20 and 1 <= x <= 27:
                px[x, y] = (120, 118, 116, 150)
            elif x in (0, 28) and 1 <= y <= 19:
                px[x, y] = (145, 145, 145, 14)
            elif 1 <= x <= 27 and 1 <= y <= 19:
                line = (x in dark_cols) + (y in dark_rows)
                v = (64, 38, 18)[line] + rnd.randint(-12, 12)
                if x in (1, 27) or y in (1, 19):
                    v = 70 + rnd.randint(-6, 6)
                v = max(4, v)
                grid[x, y] = line
                px[x, y] = (v + 2, v, max(0, v - 4), 255)
    # lit dots, 4x supersampled for soft round edges like vanilla
    S = 4
    mask = Image.new("L", (30 * S, 22 * S), 0)
    d = ImageDraw.Draw(mask)
    dots = [(5, 5), (8.5, 7.5), (12, 10.5), (8.5, 13.5), (5, 16),   # >
            (15.5, 16.5), (18.5, 16.5), (21.5, 16.5), (24.5, 16.5)]  # _
    for cx, cy in dots:
        d.ellipse([(cx - 2.0) * S, (cy - 1.6) * S, (cx + 2.0) * S, (cy + 1.6) * S], fill=255)
    mask = mask.resize((30, 22), Image.LANCZOS)
    m = mask.load()
    for (x, y), line in grid.items():
        k = m[x, y] / 255
        if k < 0.08:
            continue
        k *= 1.35 * (1.0, 0.82, 0.65)[line] * rnd.uniform(0.9, 1.05)
        k = min(1.0, k)
        target = LIT_PEAK if k > 0.9 else LIT
        r, g, b, _ = px[x, y]
        px[x, y] = (int(r + (target[0] - r) * k), int(g + (target[1] - g) * k), int(b + (target[2] - b) * k), 255)
    return img


# Only needed when USE_WASH is on: path to the vanilla arithmetic-combinator icon, e.g.
# <Factorio>/data/base/graphics/icons/arithmetic-combinator.png (set FACTORIO_ICON).
VANILLA_ICON = os.environ.get("FACTORIO_ICON")
IVORY = (232, 228, 214)
USE_WASH = False  # only for a lightening (overlay) body tint such as ivory


def ivory_wash(vanilla):
    """Flat ivory layer shaped like the vanilla icon (its alpha, minus the red/green wires), so the
    icon matches the ivory-tinted body. Icons cannot use overlay tints, and plain tints only darken.
    Only the silhouette is taken from the vanilla icon; no vanilla pixels are copied."""
    w, h = vanilla.size
    wash = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    src, dst = vanilla.load(), wash.load()
    for y in range(h):
        for x in range(w):
            r, g, b, a = src[x, y]
            wire = (r > g + 40 and r > b + 40) or (g > r + 40 and g > b + 30)
            if a and not wire:
                dst[x, y] = IVORY + (a * 105 // 255,)
    return wash


def icon():
    """Optional ivory wash plus a ">_" screen over the vanilla icon's "+" (about x 18..46, y 12..32 at 64 px)."""
    vanilla = None
    if USE_WASH:
        if not VANILLA_ICON:
            raise SystemExit("USE_WASH needs FACTORIO_ICON set to the vanilla arithmetic-combinator icon")
        vanilla = Image.open(VANILLA_ICON).convert("RGBA")
    out = Image.new("RGBA", (120, 64), (0, 0, 0, 0))
    big = Image.new("RGBA", (64, 64), (0, 0, 0, 0))
    big.alpha_composite(display(seed=2).resize((28, 20), Image.LANCZOS), (18, 12))
    x = 0
    for size in (64, 32, 16, 8):
        if USE_WASH:
            level = ivory_wash(vanilla.crop((x, 0, x + size, size)))
        else:
            level = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        level.alpha_composite(big if size == 64 else big.resize((size, size), Image.LANCZOS))
        out.alpha_composite(level, (x, 0))
        x += size
    return out


SIGNAL_FONT = os.environ.get(
    "FACTORIO_SIGNAL_FONT",
    "C:/Program Files (x86)/Steam/steamapps/common/Factorio/data/core/fonts/DejaVuSans-Bold.ttf")
SIGNAL_CHARS = {"run": "\u25B6", "stop": "\u25A0", "reset": "\u21BB"}  # ▶ ■ ↻
SIGNAL_GLYPH_SIZE = {"run": 28, "stop": 22, "reset": 30}  # ink extent in 64 px units
SIGNAL_FACE = (44, 112, 52)  # PCB green, as the body tint
SIGNAL_INK = (229, 229, 229)  # vanilla signal white


def _signal_glyph(kind, S):
    """L mask (64*S) of the DejaVu Sans Bold glyph for a control signal, centred."""
    from PIL import ImageFont
    font = ImageFont.truetype(SIGNAL_FONT, 50 * S)
    tmp = Image.new("L", (100 * S, 100 * S), 0)
    ImageDraw.Draw(tmp).text((10 * S, 10 * S), SIGNAL_CHARS[kind], font=font, fill=255)
    tmp = tmp.crop(tmp.getbbox())
    k = SIGNAL_GLYPH_SIZE[kind] * S / max(tmp.size)
    tmp = tmp.resize((max(1, round(tmp.width * k)), max(1, round(tmp.height * k))), Image.LANCZOS)
    mask = Image.new("L", (64 * S, 64 * S), 0)
    mask.paste(tmp, ((64 * S - tmp.width) // 2, (64 * S - tmp.height) // 2))
    return mask


def signal_icon(kind):
    """64px + 32/16/8 mipmaps (120x64) for the run / stop / reset control signals: a white Unicode
    glyph (DejaVu Sans Bold, read from the Factorio install) on a PCB-green tile shaped like the
    vanilla letter/symbol signal tiles."""
    S = 4
    big = Image.new("RGBA", (64 * S, 64 * S), (0, 0, 0, 0))
    d = ImageDraw.Draw(big)
    box = [4 * S, 4 * S, 60 * S - 1, 61 * S - 1]
    d.rounded_rectangle(box, radius=5 * S, fill=(36, 35, 36, 255))  # bottom edge shadow
    d.rounded_rectangle([box[0], box[1], box[2], box[3] - 2 * S], radius=5 * S,
                        fill=tuple(min(255, v + 30) for v in SIGNAL_FACE) + (255,))  # top highlight
    d.rounded_rectangle([box[0], box[1] + 2 * S, box[2], box[3] - 2 * S], radius=5 * S,
                        fill=SIGNAL_FACE + (255,))
    ink = Image.new("RGBA", big.size, SIGNAL_INK + (255,))
    ink.putalpha(_signal_glyph(kind, S))
    big.alpha_composite(ink)
    out = Image.new("RGBA", (120, 64), (0, 0, 0, 0))
    x = 0
    for size in (64, 32, 16, 8):
        out.alpha_composite(big.resize((size, size), Image.LANCZOS), (x, 0))
        x += size
    return out


THUMB_SRC = os.path.join(HERE, "..", "thumbnail.webp")
THUMB_SIZE = 288


def thumbnail(src=THUMB_SRC):
    """288x288 mod portal thumbnail from the source image (any size; a non-square one is centred
    on a transparent square, never stretched). Returns None if the source is missing."""
    if not os.path.exists(src):
        return None
    img = Image.open(src).convert("RGBA")
    w, h = img.size
    if w != h:
        side = max(w, h)
        square = Image.new("RGBA", (side, side), (0, 0, 0, 0))
        square.paste(img, ((side - w) // 2, (side - h) // 2))
        img = square
    return img.resize((THUMB_SIZE, THUMB_SIZE), Image.LANCZOS)


def save_thumbnail(src=THUMB_SRC):
    img = thumbnail(src)
    if img is None:
        print("skipped thumbnail.png: no source image at " + os.path.normpath(src))
        return
    if img.getchannel("A").getextrema() == (255, 255):  # fully opaque: save as RGB
        img = img.convert("RGB")
    img.save(os.path.join(HERE, "..", "thumbnail.png"), optimize=True)


def main():
    os.makedirs(os.path.join(HERE, "entity"), exist_ok=True)
    os.makedirs(os.path.join(HERE, "icons"), exist_ok=True)
    display().save(os.path.join(HERE, "entity", "macroprocessor-display.png"), optimize=True)
    icon().save(os.path.join(HERE, "icons", "macroprocessor-overlay.png"), optimize=True)
    for kind in ("run", "stop", "reset"):
        signal_icon(kind).save(os.path.join(HERE, "icons", "signal-" + kind + ".png"), optimize=True)
    save_thumbnail()


if __name__ == "__main__":
    # python graphics/generate.py thumbnail [SOURCE]  regenerates only the thumbnail
    if len(sys.argv) > 1 and sys.argv[1] == "thumbnail":
        save_thumbnail(sys.argv[2] if len(sys.argv) > 2 else THUMB_SRC)
    else:
        main()
