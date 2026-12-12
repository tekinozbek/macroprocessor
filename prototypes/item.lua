local graphics = require("prototypes.graphics")

data:extend({
  {
    type = "item",
    name = "macroprocessor",
    icons = graphics.icons(),
    subgroup = "circuit-network",
    order = "c[combinators]-z[macroprocessor]",
    place_result = "macroprocessor",
    stack_size = 50,
  },
})
