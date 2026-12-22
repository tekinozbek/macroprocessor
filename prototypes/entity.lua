local util = require("util")
local graphics = require("prototypes.graphics")

-- Main entity: an arithmetic combinator body gives us separate input/output
-- connectors, power draw and the standard combinator look. The VM (control
-- stage) reads the input side and never uses the arithmetic logic itself.
local main = table.deepcopy(data.raw["arithmetic-combinator"]["arithmetic-combinator"])
main.name = "macroprocessor"
main.icons = graphics.icons()
main.icon = nil
main.minable = { mining_time = 0.1, result = "macroprocessor" }
main.fast_replaceable_group = nil
main.next_upgrade = nil
main.sprites = graphics.entity_sprites(main.sprites)
graphics.apply_display(main)
main.frozen_patch = nil -- (drawn for the vanilla combinator's shape)

-- Hidden output entity: a constant combinator stacked on the main entity and
-- wired (script wires) to its output connectors. The VM writes output signals
-- into its control behavior sections.
local output = table.deepcopy(data.raw["constant-combinator"]["constant-combinator"])
output.name = "macroprocessor-output"
output.icon = "__base__/graphics/icons/constant-combinator.png"
output.icons = nil
output.hidden = true
output.minable = nil
output.corpse = nil
output.dying_explosion = nil
output.fast_replaceable_group = nil
output.next_upgrade = nil
output.selectable_in_game = false
output.selection_box = nil
output.collision_box = { { -0.1, -0.1 }, { 0.1, 0.1 } }
output.collision_mask = { layers = {} }
output.flags = {
  "placeable-off-grid", "not-on-map", "not-blueprintable", "not-deconstructable",
  "not-rotatable", "hide-alt-info", "not-flammable", "no-copy-paste",
  "not-in-kill-statistics", "not-upgradable",
}
output.sprites = util.empty_sprite()
output.activity_led_sprites = util.empty_sprite()
output.activity_led_light = nil
output.draw_circuit_wires = false
output.draw_copper_wires = false
output.heating_energy = nil -- never freezes: the main entity does (see data-updates.lua)
output.frozen_patch = nil

data:extend({ main, output })
