# Graphics

The Macroprocessor reuses the vanilla arithmetic-combinator body (sprites, shadow, wire points,
activity LEDs) from `__base__`, optionally tinted (`BODY_TINT` in `prototypes/graphics.lua`), and
layers its own art on top. No vanilla PNGs are shipped here.

- `entity/macroprocessor-display.png`: 30x22 dot-matrix `>_`, drawn as glow in place of every
  arithmetic operator symbol (only visible while powered).
- `icons/macroprocessor-overlay.png`: 64px icon with 32/16/8 mipmaps, layered on the vanilla icon.
- `icons/signal-{run,stop,reset}.png`: control signal icons (64px + mipmaps), white ▶ ■ ↻ on a
  PCB-green tile shaped like the vanilla letter/symbol signals.
- `../thumbnail.png`: 288x288 mod portal thumbnail, scaled down from `thumbnail.webp` in the mod
  root (Lanczos; a non-square source is centred on a transparent square). Swap the webp and run
  `python graphics/generate.py thumbnail` (or pass another image: `... thumbnail path/to/art.png`).

All are generated: `python graphics/generate.py` (needs Pillow). Wiring is in
`prototypes/graphics.lua`; set `USE_CUSTOM = false` there to go back to the tinted placeholder.

## Credits

The ▶ ■ ↻ glyphs in the signal icons are rendered from DejaVu Sans Bold (read from Factorio's
`data/core/fonts` at generation time; the font file is not shipped). DejaVu fonts are free
software: Bitstream Vera license plus public domain changes, see https://dejavu-fonts.github.io/License.html.
