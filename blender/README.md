# Blender model

The Macroprocessor entity art is a Blender model, built and rendered headless from Python
(Blender 5.3, Cycles; an NVIDIA GPU is used through OptiX if present).

    blender -b --factory-startup -P blender/build_and_render.py -- --samples 256
    python blender/compose.py --factorio <Factorio install folder> --install

- `build_and_render.py` builds the model (saved as `macroprocessor.blend`) and renders it at
  Factorio's angle (orthographic, 45 degrees, 1 Blender unit = 1 tile, 128 px/tile) for N, E, S, W:
  body, shadow (shadow catcher), screen/nixie glow and activity LED passes, plus an icon and a
  view from the thumbnail's angle. Renders go to `blender/out/`.
- `compose.py` downsamples to hi-res (64 px/tile, `scale = 0.5`) four-frame sheets, works out the
  sprite shifts and the wire connection points from the 3D terminal posts, and writes previews
  (including a mockup next to the vanilla combinators) to `blender/out/preview/`.
  With `--install` it copies the sheets to `graphics/entity/macroprocessor/`, the icon to
  `graphics/icons/macroprocessor.png`, and writes `prototypes/model.lua`, which
  `prototypes/graphics.lua` reads.

The terminal always faces the camera, so the screen reads in every direction. The 1x2 base plate
turns with the entity and carries the wire terminals: inputs on the south end, outputs on the north
end, marked with painted arrows (input points in, output points out). The end that is at the back
gets its posts raised on masts so the terminal does not hide them.

The icon shows only the terminal. The base plate and the wire terminals are left out, so that the
screen and keyboard are as large as possible.
