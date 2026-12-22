-- Heat: on a planet that needs heating (Aquilo) a Macroprocessor freezes like the arithmetic
-- combinator, with the same heating energy. Space Age sets that in its data.lua, which can load
-- after ours, so it is copied here, when every mod's data.lua has run. Without the freezing
-- feature (no Space Age) nothing is set. The hidden output combinators never need heat.
if feature_flags and feature_flags["freezing"] then
  local main = data.raw["arithmetic-combinator"]["macroprocessor"]
  local vanilla = data.raw["arithmetic-combinator"]["arithmetic-combinator"]
  main.heating_energy = main.heating_energy or vanilla.heating_energy
end
