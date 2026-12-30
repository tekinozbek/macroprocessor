"""Generates the Macroprocessor's flat art (requires Pillow): python graphics/generate.py
Only the thumbnail: python graphics/generate.py thumbnail [SOURCE]

All output is drawn from scratch. The entity sprites and the item icon come from the Blender model
instead (blender/compose.py --install, see blender/README.md).

Outputs:
  icons/signal-{run,stop,pause,reset}.png  control signal icons (120x64 with mipmaps)
  icons/tool-{add,rename,delete,share,copy,book}.png  32x32 light glyphs for the editor's Library buttons
  icons/tool-{follow,clear}.png      32x32 light glyphs for the console's buttons
  icons/tool-{undo,redo}.png         32x32 light glyphs for the editor's Undo and Redo buttons
  icons/media-{run,pause,stop,reset}.png  32x32 light glyphs for the Run / Pause / Stop / Reset
                                     buttons: the control signals' glyphs without the tile
  icons/media-step.png               the Step button: a play triangle against a bar
  ../thumbnail.png                   288x288 mod portal thumbnail, scaled from ../thumbnail.webp
                                     (or SOURCE); skipped if the source is missing
"""
import os
import sys
from PIL import Image, ImageDraw

HERE = os.path.dirname(os.path.abspath(__file__))

# DejaVuSans-Bold.ttf, from data/core/fonts/ in the Factorio install
SIGNAL_FONT = os.environ.get("FACTORIO_SIGNAL_FONT")
SIGNAL_CHARS = {"run": "\u25B6", "stop": "\u25A0", "reset": "\u21BB"}  # ▶ ■ ↻ (pause is drawn: ❚❚)
SIGNAL_GLYPH_SIZE = {"run": 28, "stop": 22, "reset": 30}  # ink extent in 64 px units
SIGNAL_FACE = (44, 112, 52)  # PCB green, as the body tint
SIGNAL_INK = (229, 229, 229)  # vanilla signal white


def _pause_glyph(S):
    """L mask (64*S) of two upright bars, as tall as the stop square and as heavy as its strokes."""
    mask = Image.new("L", (64 * S, 64 * S), 0)
    d = ImageDraw.Draw(mask)
    h, w, gap = 24, 7, 6
    top = (64 - h) / 2
    left = (64 - (2 * w + gap)) / 2
    for x in (left, left + w + gap):
        d.rounded_rectangle([x * S, top * S, (x + w) * S - 1, (top + h) * S - 1], radius=1 * S, fill=255)
    return mask


def _signal_glyph(kind, S):
    """L mask (64*S) of the DejaVu Sans Bold glyph for a control signal, centred."""
    if kind == "pause":
        return _pause_glyph(S)
    from PIL import ImageFont
    if not SIGNAL_FONT:
        sys.exit("set FACTORIO_SIGNAL_FONT to data/core/fonts/DejaVuSans-Bold.ttf in the Factorio install")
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
    """64px + 32/16/8 mipmaps (120x64) for the run / stop / pause / reset control signals: a white Unicode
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


def tool_icon(kind):
    """32x32 light glyph for the editor's small library buttons (frame_action_button style, like
    the window's close button): add (+), rename (pencil), delete (trash can), share (an arrow down
    into a tray: the program moves down to the Shared library), copy (two sheets), book (a closed
    blueprint book with a ribbon). Drawn 4x and downsampled."""
    S = 4
    n = 32 * S
    img = Image.new("RGBA", (n, n), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    ink = (226, 226, 226, 255)
    if kind == "add":
        d.rectangle([14 * S, 6 * S, 18 * S - 1, 26 * S - 1], fill=ink)
        d.rectangle([6 * S, 14 * S, 26 * S - 1, 18 * S - 1], fill=ink)
    elif kind == "rename":
        # pencil from bottom-left to top-right: body, ferrule, tip
        body = Image.new("RGBA", (n, n), (0, 0, 0, 0))
        b = ImageDraw.Draw(body)
        b.rectangle([9 * S, 13 * S, 25 * S, 19 * S - 1], fill=ink)          # body
        b.rectangle([26 * S, 13 * S, 28 * S, 19 * S - 1], fill=ink)         # eraser end
        b.polygon([(9 * S, 13 * S), (9 * S, 19 * S - 1), (3 * S, 16 * S)], fill=ink)  # tip
        body = body.rotate(45, resample=Image.BICUBIC, center=(n / 2, n / 2))
        img.alpha_composite(body)
        d.rectangle([6 * S, 27 * S, 26 * S, 28 * S], fill=ink)              # line underneath
    elif kind == "delete":
        d.rectangle([7 * S, 7 * S, 25 * S - 1, 9 * S - 1], fill=ink)        # lid
        d.rectangle([13 * S, 4 * S, 19 * S - 1, 7 * S - 1], fill=ink)       # handle
        d.polygon([(9 * S, 11 * S), (23 * S, 11 * S), (21 * S, 28 * S), (11 * S, 28 * S)], fill=ink)
        for x in (13, 16, 19):                                              # slots
            d.rectangle([x * S - S // 2, 14 * S, x * S + S // 2, 25 * S], fill=(0, 0, 0, 0))
    elif kind == "share":
        d.rectangle([14 * S, 3 * S, 18 * S - 1, 14 * S], fill=ink)                     # shaft
        d.polygon([(8 * S, 12 * S), (24 * S, 12 * S), (16 * S, 20 * S)], fill=ink)    # head
        d.rectangle([4 * S, 18 * S, 7 * S - 1, 28 * S - 1], fill=ink)                  # tray: left
        d.rectangle([25 * S, 18 * S, 28 * S - 1, 28 * S - 1], fill=ink)                # right
        d.rectangle([4 * S, 25 * S, 28 * S - 1, 28 * S - 1], fill=ink)                 # bottom
    elif kind == "copy":
        # two sheets, the front one with a clear edge around it
        d.rectangle([5 * S, 4 * S, 19 * S - 1, 22 * S - 1], fill=ink)                  # back
        d.rectangle([7 * S + S // 2, 6 * S + S // 2, 16 * S + S // 2, 19 * S + S // 2], fill=(0, 0, 0, 0))
        d.rectangle([11 * S, 8 * S, 29 * S - 1, 30 * S - 1], fill=(0, 0, 0, 0))
        d.rectangle([13 * S, 10 * S, 27 * S - 1, 28 * S - 1], fill=ink)                # front
    elif kind == "book":
        d.rectangle([6 * S, 4 * S, 26 * S - 1, 28 * S - 1], fill=ink)                  # cover
        d.rectangle([9 * S, 4 * S, 10 * S + S // 2, 23 * S], fill=(0, 0, 0, 0))        # spine
        d.rectangle([8 * S, 23 * S, 26 * S - 1, 25 * S - 1], fill=(0, 0, 0, 0))        # pages
        d.polygon([(17 * S, 4 * S), (22 * S, 4 * S), (22 * S, 15 * S), (19 * S + S // 2, 12 * S), (17 * S, 15 * S)],
                  fill=(0, 0, 0, 0))                                                   # ribbon
    elif kind == "follow":
        # arrow down onto a bar: the console follows the newest line
        d.rectangle([14 * S, 4 * S, 18 * S - 1, 17 * S], fill=ink)                     # shaft
        d.polygon([(7 * S, 15 * S), (25 * S, 15 * S), (16 * S, 24 * S)], fill=ink)    # head
        d.rectangle([6 * S, 25 * S, 26 * S - 1, 28 * S - 1], fill=ink)                 # bar
    elif kind == "clear":
        # lines of text, struck out by a cross
        for y in (7, 13, 19, 25):
            d.rectangle([4 * S, y * S, (17 if y > 16 else 28) * S - 1, (y + 2) * S], fill=ink)
        w = 3 * S
        d.line([(20 * S, 17 * S), (28 * S, 27 * S)], fill=ink, width=w)
        d.line([(28 * S, 17 * S), (20 * S, 27 * S)], fill=ink, width=w)
    elif kind in ("undo", "redo"):
        # an arrow that turns back to the left; redo is its mirror image
        d.polygon([(3 * S, 11 * S), (12 * S, 3 * S), (12 * S, 19 * S)], fill=ink)      # head
        d.rectangle([11 * S, 9 * S, 19 * S, 13 * S - 1], fill=ink)                     # top
        d.arc([10 * S, 9 * S, 28 * S, 27 * S], -90, 90, fill=ink, width=4 * S)         # bend
        d.rectangle([9 * S, 23 * S, 19 * S, 27 * S - 1], fill=ink)                     # tail
        if kind == "redo":
            img = img.transpose(Image.FLIP_LEFT_RIGHT)
    return img.resize((32, 32), Image.LANCZOS)


def media_icon(kind):
    """32x32 light glyph for the editor's Run / Pause / Stop / Reset buttons: the same glyph as the
    matching control signal (_signal_glyph), without its green tile, so the buttons and the
    circuit signals match. Tool buttons invert it when they are disabled."""
    S = 4
    if kind == "step":  # no signal of its own: a smaller run triangle against a bar, like ▶|
        mask = Image.new("L", (64 * S, 64 * S), 0)
        d = ImageDraw.Draw(mask)
        d.polygon([(20 * S, 20 * S), (20 * S, 44 * S), (38 * S, 32 * S)], fill=255)
        d.rounded_rectangle([39 * S, 20 * S, 46 * S - 1, 44 * S - 1], radius=1 * S, fill=255)
    else:
        mask = _signal_glyph(kind, S)  # 64*S, the glyph about 24..30 units across
    mask = mask.crop((10 * S, 10 * S, 54 * S, 54 * S))  # 44 units around the centre
    img = Image.new("RGBA", mask.size, (240, 240, 240, 255))
    img.putalpha(mask)
    return img.resize((32, 32), Image.LANCZOS)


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
    os.makedirs(os.path.join(HERE, "icons"), exist_ok=True)
    for kind in ("run", "stop", "pause", "reset"):
        signal_icon(kind).save(os.path.join(HERE, "icons", "signal-" + kind + ".png"), optimize=True)
    for kind in ("run", "pause", "stop", "reset", "step"):
        media_icon(kind).save(os.path.join(HERE, "icons", "media-" + kind + ".png"), optimize=True)
    for kind in ("add", "rename", "delete", "share", "follow", "clear", "undo", "redo", "copy", "book"):
        tool_icon(kind).save(os.path.join(HERE, "icons", "tool-" + kind + ".png"), optimize=True)
    save_thumbnail()


if __name__ == "__main__":
    # python graphics/generate.py thumbnail [SOURCE]  regenerates only the thumbnail
    if len(sys.argv) > 1 and sys.argv[1] == "thumbnail":
        save_thumbnail(sys.argv[2] if len(sys.argv) > 2 else THUMB_SRC)
    else:
        main()
