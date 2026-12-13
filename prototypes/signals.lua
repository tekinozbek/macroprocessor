-- Circuit control signals: run / pause / stop / reset a Macroprocessor from its input wires.
local function signal(kind, order)
  return {
    type = "virtual-signal",
    name = "macroprocessor-" .. kind,
    icon = "__macroprocessor__/graphics/icons/signal-" .. kind .. ".png",
    icon_size = 64,
    subgroup = "macroprocessor-signals",
    order = order,
  }
end

data:extend({
  { type = "item-subgroup", name = "macroprocessor-signals", group = "signals", order = "zz[macroprocessor]" },
  signal("run", "a[run]"),
  signal("pause", "b[pause]"),
  signal("stop", "c[stop]"),
  signal("reset", "d[reset]"),
})
