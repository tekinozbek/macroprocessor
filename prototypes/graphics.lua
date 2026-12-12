-- All visuals for the mod live here so placeholder art can be swapped in one place.
--
-- Custom art: the vanilla arithmetic-combinator body (from __base__, optionally tinted) with our
-- own PNGs layered on top: a ">_" display in place of the operator symbols, and an icon overlay. Regenerate the PNGs with `python graphics/generate.py`.
-- Set USE_CUSTOM = false to fall back to the tinted vanilla placeholder.

local USE_CUSTOM = true
local TINT = { r = 0.55, g = 0.85, b = 1.0, a = 1.0 }

local util = require("util")

local M = {}

-- Recursively tint every non-shadow sprite layer in a sprite definition.
local function tint_layers(t)
  if type(t) ~= "table" then return end
  if (t.filename or t.filenames or t.stripes) and not t.draw_as_shadow then
    t.tint = TINT
  end
  for _, v in pairs(t) do
    if type(v) == "table" then tint_layers(v) end
  end
end

---------------------------------------------------------------------------
-- Custom art (fill these in when final sprites exist)
---------------------------------------------------------------------------
-- Body tint for the custom look (nil = untinted vanilla body). BODY_TINT_OVERLAY uses overlay
-- blending, which can lighten the body (plain tints only darken).
local BODY_TINT = { r = 0.42, g = 0.88, b = 0.45, a = 1.0 } -- PCB green
local BODY_TINT_OVERLAY = false

local function apply_tint(layer)
  if BODY_TINT and not layer.draw_as_shadow then
    layer.tint = BODY_TINT
    layer.tint_as_overlay = BODY_TINT_OVERLAY or nil
  end
end

local function custom_icons()
  -- Icons have no overlay tints, so only a plain (darkening) tint is applied here.
  local base = { icon = "__base__/graphics/icons/arithmetic-combinator.png", icon_size = 64 }
  if BODY_TINT and not BODY_TINT_OVERLAY then base.tint = BODY_TINT end
  return { base, { icon = "__macroprocessor__/graphics/icons/macroprocessor-overlay.png", icon_size = 64 } }
end

local function custom_entity_sprites(base_sprites)
  for _, dir in pairs({ "north", "east", "south", "west" }) do
    local sprite = base_sprites[dir]
    for _, layer in pairs(sprite and sprite.layers or {}) do apply_tint(layer) end
  end
  return base_sprites
end

local SYMBOLS = {
  "plus", "minus", "multiply", "divide", "modulo", "power",
  "left_shift", "right_shift", "and", "or", "xor",
}

local function custom_display()
  local function at(y)
    return util.draw_as_glow({
      filename = "__macroprocessor__/graphics/entity/macroprocessor-display.png",
      width = 30,
      height = 22,
      scale = 0.5,
      shift = util.by_pixel(0, y),
    })
  end
  return { north = at(-4.5), east = at(-10.5), south = at(-4.5), west = at(-10.5) }
end

---------------------------------------------------------------------------
-- Public API
---------------------------------------------------------------------------
function M.icons()
  if USE_CUSTOM then return custom_icons() end
  return { { icon = "__base__/graphics/icons/arithmetic-combinator.png", icon_size = 64, tint = TINT } }
end

-- Takes the copied vanilla `sprites` table, returns the one to use.
function M.entity_sprites(base_sprites)
  if USE_CUSTOM then return custom_entity_sprites(base_sprites) end
  tint_layers(base_sprites)
  return base_sprites
end

-- Replaces the arithmetic operator displays with the ">_" display (all operators look the same).
function M.apply_display(entity)
  if not USE_CUSTOM then return end
  for _, name in ipairs(SYMBOLS) do
    entity[name .. "_symbol_sprites"] = custom_display()
  end
end

return M
