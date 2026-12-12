local tech = data.raw.technology["circuit-network"]
if tech then
  tech.effects = tech.effects or {}
  table.insert(tech.effects, { type = "unlock-recipe", recipe = "macroprocessor" })
end
