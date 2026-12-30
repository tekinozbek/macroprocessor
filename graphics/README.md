# Graphics

The entity is a Blender model; nothing from `__base__` is drawn or shipped. Its sources and render
scripts are in `../blender/` (see `../blender/README.md`).
`python blender/compose.py --factorio <Factorio install folder> --install` writes these files, plus `../prototypes/model.lua` with the sprite sizes, shifts and wire connection
points that `../prototypes/graphics.lua` reads:

- `entity/macroprocessor/body.png`, `shadow.png`: the body and its shadow, four frames (N, E, S, W)
  at 64 px per tile, drawn at `scale = 0.5`.
- `entity/macroprocessor/screen.png`: the screen and nixie glow, drawn as a glow in place of the
  arithmetic operator symbols, so it only shows while the processor has power.
- `entity/macroprocessor/led.png`: the activity LED.
- `icons/macroprocessor.png`: the item and entity icon, 64px with 32/16/8 mipmaps.

`python graphics/generate.py` (needs Pillow) draws the flat art:

- `icons/signal-{run,stop,pause,reset}.png`: the control signal icons (64px plus mipmaps). They
  show a white ▶ ■ ❚❚ ↻ on a PCB-green tile shaped like the vanilla letter and symbol signals.
- `icons/tool-{add,rename,delete,share,copy,book}.png`: 32x32 light glyphs (+, pencil, trash can, share
  arrow, two sheets, book)
  for the small buttons in the editor's Library sidebar, and `icons/tool-{follow,clear}.png` (arrow
  to a bar, struck-out lines) for the console's follow and clear buttons.
- `icons/media-{run,pause,stop,reset,step}.png`: 32x32 light glyphs for the editor's Run, Pause,
  Stop, Reset and Step buttons: the same glyphs as the control signals, without the tile. Step is a
  small run triangle against a bar.
- `../thumbnail.png`: the 288x288 mod portal thumbnail, scaled down (Lanczos) from `thumbnail.webp`
  in the mod root. A non-square source is centred on a transparent square. To change it, replace the
  webp and run `python graphics/generate.py thumbnail`, or pass another image:
  `... thumbnail path/to/art.png`.

The signal icons are wired up in `prototypes/signals.lua`, the button icons in `prototypes/gui.lua`.

## Credits

The ▶ ■ ↻ glyphs in the signal icons are rendered from DejaVu Sans Bold (the pause bars are drawn). The font is read from
Factorio's `data/core/fonts` when the icons are generated (set `FACTORIO_SIGNAL_FONT` to
`DejaVuSans-Bold.ttf` there), and the font file is not shipped. DejaVu
fonts are free software under the Bitstream Vera license plus public domain changes; see
https://dejavu-fonts.github.io/License.html.
