-- Checks what other mods add to the Library (docs/library-mods.md), so that a mistake shows when the
-- game starts and says which mod it is in.
local packs = require("script.packs")
local compiler = require("script.compiler")

local taken = {} -- prefix -> the prototype that has it
local names = {}
for name, proto in pairs(data.raw["mod-data"] or {}) do
  if proto.data_type == packs.DATA_TYPE then names[#names + 1] = name end
end
table.sort(names)
for _, name in ipairs(names) do
  local content = data.raw["mod-data"][name].data
  local problem = packs.problem(content, compiler)
  if not problem and taken[content.prefix] then
    problem = "\"" .. taken[content.prefix] .. "\" already adds a library called \"" .. content.prefix
      .. "\". Turn off one of the two mods"
  end
  if problem then error("Macroprocessor can't use the library \"" .. name .. "\": " .. problem .. ".", 0) end
  taken[content.prefix] = name
  for _, warning in ipairs(packs.warnings(content, compiler.parses)) do
    log("Macroprocessor: the library \"" .. name .. "\": " .. warning .. ".")
  end
end
