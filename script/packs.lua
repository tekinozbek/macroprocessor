-- Programs that other mods add: library mods. docs/library-mods.md explains it to their authors.
--
-- A library mod has a mod-data prototype with data_type = "macroprocessor-library" and
--   data = { prefix = "std", programs = { control = { source = "...", description = LocalisedString|nil } } }
-- Programs import them as std.network, and the editor lists them under the prototype's localised_name.
-- Nothing of them is in the save: like all prototypes, they are the same until the game is started again.
-- data-final-fixes.lua checks them with M.problem, so what is read here is right.

local doc = require("script.doc")

local M = {}

M.DATA_TYPE = "macroprocessor-library"

local cache

-- { [prefix] = { prefix, title, tooltip = LocalisedString, programs = { [name] = { source, description } } } }
function M.all()
  if cache then return cache end
  local packs = {}
  -- (the plain-Lua tests have no prototypes)
  local found = rawget(_G, "prototypes") and prototypes.mod_data or {}
  for _, proto in pairs(found) do
    if proto.data_type == M.DATA_TYPE then
      local data = proto.data
      packs[data.prefix] = { prefix = data.prefix, title = proto.localised_name,
        tooltip = proto.localised_description, programs = data.programs }
    end
  end
  cache = packs
  return packs
end

-- The prefixes, sorted.
function M.prefixes()
  local list = {}
  for prefix in pairs(M.all()) do list[#list + 1] = prefix end
  table.sort(list)
  return list
end

-- { [name] = program } of a library mod. Empty if the mod isn't there.
function M.programs(prefix)
  local pack = M.all()[prefix]
  return pack and pack.programs or {}
end

-- What is wrong with the data of a library mod, or nil. compiler: script/compiler.lua.
function M.problem(data, compiler)
  local prefix, programs = data.prefix, data.programs
  if type(prefix) ~= "string" or not prefix:match("^[%a_][%w_]*$") then
    return "prefix must be a name like \"std\""
  end
  if #prefix > 40 then return "prefix can have up to 40 letters, digits and _" end
  if prefix == "shared" then return "prefix can't be \"shared\", that is the Shared library" end
  if type(programs) ~= "table" or next(programs) == nil then return "programs must be a table with at least one program" end
  for name, program in pairs(programs) do
    if type(name) ~= "string" or not name:match("^[%a_][%w_]*$") or #name > 40 then
      return "\"" .. tostring(name) .. "\" can't be the name of a program: use up to 40 letters, digits and _"
    end
    if type(program) ~= "table" or type(program.source) ~= "string" then
      return "the program \"" .. name .. "\" needs a source, which is a string"
    end
    if #program.source > compiler.MAX_SOURCE then
      return "the program \"" .. name .. "\" is longer than " .. compiler.MAX_SOURCE .. " characters"
    end
    local about = program.description
    if about ~= nil and type(about) ~= "string" and type(about) ~= "table" then
      return "the description of the program \"" .. name .. "\" must be a string or a localised string"
    end
    -- (reserved words and builtins: the compiler knows them)
    local path = prefix .. "." .. name
    for _, line in ipairs({ "import " .. path .. "\n", "from " .. prefix .. " import " .. name .. "\n" }) do
      local prog, err = compiler.compile(line, function() end, { libraries = { [prefix] = true },
        modules = function(n) return n == path and "x = 1\n" or nil end })
      if not prog then return "programs can't import \"" .. path .. "\": " .. err end
    end
  end
end

-- What looks wrong in the data of a library mod, but doesn't stop the game: it goes in the log. Fields that this
-- version doesn't know are allowed, so that a mod can use new ones and still work with an older Macroprocessor.
-- parses(source) -> true, or nil and an error.
local FIELDS = { prefix = true, programs = true }
local PROGRAM_FIELDS = { source = true, description = true }
function M.warnings(data, parses)
  local out = {}
  for field in pairs(data) do
    if not FIELDS[field] then out[#out + 1] = "it has an unknown field \"" .. tostring(field) .. "\"" end
  end
  for name, program in pairs(data.programs) do
    for field in pairs(program) do
      if not PROGRAM_FIELDS[field] then
        out[#out + 1] = "the program \"" .. name .. "\" has an unknown field \"" .. tostring(field) .. "\""
      end
    end
    local ok, err = parses(program.source)
    if not ok then out[#out + 1] = "the program \"" .. name .. "\" doesn't compile: " .. tostring(err) end
  end
  table.sort(out)
  return out
end

-- help(std), help(std.network), help(std.network.send) in the console. Returns the help, or nil and
-- what is wrong (nil: no library mod has that prefix).
function M.help(topic)
  local prefix, name = topic:match("^([%a_][%w_]*)%.?(.*)$")
  local pack = prefix and M.all()[prefix]
  if not pack then return nil end
  if name ~= "" then
    local text, problem = doc.find(topic, function(path)
      local program = pack.programs[path:sub(#prefix + 2)]
      return program and program.source
    end)
    if text then return text end
    return nil, problem or "The " .. prefix .. " library has no program called '" .. name .. "'. Try help(" .. prefix .. ")."
  end
  local names, out = {}, { "## The " .. prefix .. " library" }
  for n in pairs(pack.programs) do names[#names + 1] = n end
  table.sort(names)
  for _, n in ipairs(names) do
    local first = doc.summary(pack.programs[n].source)
    out[#out + 1] = "  " .. prefix .. "." .. n .. (first and ": " .. first or "")
  end
  out[#out + 1] = ""
  out[#out + 1] = "help(" .. prefix .. "." .. names[1] .. ") explains one of them."
  return table.concat(out, "\n")
end

return M
