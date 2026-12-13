-- All visuals for the mod live here.
--
-- The entity is a Blender model (sources and render scripts in blender/, see blender/README.md),
-- rendered at Factorio's camera angle into four-direction sheets under graphics/entity/macroprocessor/:
-- body, shadow, screen glow (drawn as the operator display, so it shows when powered) and the
-- activity LED. prototypes/model.lua is generated alongside them and holds sizes, shifts and the
-- wire connection points that match the model's terminal posts.

local util = require("util")
local model = require("prototypes.model")

local M = {}

local DIRS = { "north", "east", "south", "west" }

-- One frame of a four-frame sheet (frames left to right: N, E, S, W).
local function frame(layer, i, extra)
  local s = {
    filename = layer.filename,
    width = layer.width,
    height = layer.height,
    x = (i - 1) * layer.width,
    shift = layer.shift,
    scale = 0.5,
  }
  for k, v in pairs(extra or {}) do s[k] = v end
  return s
end

local function four(layer, extra, glow)
  local t = {}
  for i, dir in ipairs(DIRS) do
    local f = frame(layer, i, extra)
    t[dir] = glow and util.draw_as_glow(f) or f
  end
  return t
end

local SYMBOLS = {
  "plus", "minus", "multiply", "divide", "modulo", "power",
  "left_shift", "right_shift", "and", "or", "xor",
}

---------------------------------------------------------------------------
-- Public API
---------------------------------------------------------------------------
function M.icons()
  return { { icon = model.icon, icon_size = 64 } }
end

-- Takes the copied vanilla `sprites` table, returns the one to use.
function M.entity_sprites(_)
  local t = {}
  for i, dir in ipairs(DIRS) do
    t[dir] = { layers = { frame(model.body, i), frame(model.shadow, i, { draw_as_shadow = true }) } }
  end
  return t
end

-- Screen glow in place of the operator symbols, the activity LED, and the wire/light positions.
function M.apply_display(entity)
  local screen = four(model.glow, nil, true)
  for _, name in ipairs(SYMBOLS) do
    entity[name .. "_symbol_sprites"] = screen
  end
  entity.activity_led_sprites = four(model.led, nil, true)
  entity.activity_led_light_offsets = model.activity_led_light_offsets
  entity.screen_light_offsets = model.screen_light_offsets
  entity.input_connection_points = model.input_connection_points
  entity.output_connection_points = model.output_connection_points
end

return M
