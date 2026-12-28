-- Differences from the last release that are wanted. tests/releases.lua fails on any other one.
--
-- A difference here means some player's program does something else after the update, or restarts. Ask
-- first (AGENTS.md, rule 8) and write it in the changelog. Each entry is under the release it differs
-- from, so after the next release it no longer applies and can go.
--
--   changelog   the words of changelog.txt that tell players about it
--   programs    function(kind, source, before, now, imports): is it about this program? imports is its
--               libraries (name -> source, {} without any). kind is "doesn't compile any more", "the
--               bytecode is different, so running programs restart", "its code belongs to other lines",
--               "the result is different" or "it takes other steps or ticks"
--   saves       function(name, before, now): the same for a program of tests/programs.lua in a save
-- Keep them narrow: match the programs that have to change, and nothing else.
local RESULT, TIMING = "the result is different", "it takes other steps or ticks"
local BYTECODE = "the bytecode is different, so running programs restart"
local NO_COMPILE = "doesn't compile any more"

-- Does this source have a top-level function or variable of its own called `name`?
local function has_own(source, name)
  source = "\n" .. source
  for _, pattern in ipairs({ "\ndef NAME%(", "\nNAME = ", "\nfor NAME in ", "\n +global NAME\n", "\nfrom [%w_.]+ import [^\n]* as NAME\n" }) do
    if source:find((pattern:gsub("NAME", name))) then return true end
  end
  return false
end

-- Does this library use the builtin `name`: is the name in it, and not as something of its own (a
-- function, a variable or a parameter)?
local function uses_builtin(source, name)
  source = "\n" .. source
  for params in source:gmatch("\n *def [%w_]+(%b())") do
    params = params:sub(2, -2):gsub("%b()", ""):gsub("%b[]", "") -- (without what is inside the defaults)
    if ("," .. params .. ","):find(", *" .. name .. " *[,=]") then return false end
  end
  return source:find("%f[%w_]" .. name .. "%f[^%w_]") and not has_own(source, name) and not source:find("\n +" .. name .. " = ")
end

-- The first of the names (words) that the program has for something of its own while one of its libraries
-- uses the builtin of that name, or nil.
local function clash(source, imports, names)
  for name in names:gmatch("%S+") do
    if has_own(source, name) then
      for _, lib in pairs(imports) do
        if uses_builtin(lib, name) then return name end
      end
    end
  end
end

return {
  ["v1.3.2"] = {
    {
      changelog = "no longer replaces the builtin in the library programs it imports",
      -- (the names are those a program could have for its own things in 1.3.2. A library that relied on the
      -- program's own function gets a compile error in the library now, about that name)
      programs = function(kind, source, _, now, imports)
        if kind ~= BYTECODE and kind ~= NO_COMPILE then return false end
        local name = clash(source, imports, "on_change on_signal on_lt on_gt on_eq on_neq on_any on_power on_empty"
          .. " on_nonempty unhook quality_of ref breakpoint random ANY_SIGNAL EVERY_SIGNAL")
        return name and (kind == BYTECODE or now:find("^%d+:%d+: in [%w_.]+, line %d+:%d+: ") and now:find(name, 1, true))
      end,
    },
    {
      changelog = "uses unhook() or quality_of() before it sets its own variable of that name",
      -- stopped at a library's own unhook or quality_of that had no value yet, and now it doesn't
      programs = function(kind, _, before, now)
        return kind == RESULT and before:find("^error\n") and now:find("^halted\n")
          and (before:find("\n[%w_.]+%.unhook=%-") or before:find("\n[%w_.]+%.quality_of=%-"))
      end,
    },
  },
  ["v1.3.1"] = {
    {
      changelog = "when a reference is on one wire and input asks for both wires",
      programs = function(kind, source, _, now)
        return kind == RESULT and now:find("^error") and source:find("ref%(input%.red%.A%)")
          and (source:find("[(, =]input%)") or source:find("[(, ]input, lambda"))
      end,
    },
    {
      changelog = "Zeros that fill up the width get separators too",
      programs = function(kind, source) return kind == RESULT and source:find("^x = format%(%-?[%d.]+, '[#0=]+%d+[,_]") end,
    },
    {
      changelog = "A float with a precision and no letter keeps a decimal or uses an exponent",
      programs = function(kind, source) return kind == RESULT and source:find("^x = format%(%-?[%de]+%.?%d*, '%.%d'%)") end,
    },
    {
      changelog = "now cost 1 extra step for each 64 characters when they look at 1,000 characters or more",
      programs = function(kind, source)
        return (kind == TIMING or kind == RESULT) and (source:find("^s = 'ab' %* 40000\n") or source:find("'\\n' * 5000", 1, true))
      end,
    },
  },
}
