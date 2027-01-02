-- Differences from the last release that are wanted. tests/releases.lua fails on any other one.
--
-- A difference here means some player's program does something else after the update, or restarts. Ask
-- first (AGENTS.md, Golden Rule) and write it in the changelog. Each entry is under the release it differs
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

-- Do the program or its imports have this pattern?
local function any(pattern, source, imports)
  if source:find(pattern) then return true end
  for _, text in pairs(imports) do if text:find(pattern) then return true end end
  return false
end

return {
  ["v1.4.2"] = {
    {
      changelog = "Deleting the last item of a list with del costs 1 step more",
      programs = function(kind, source, _, _, imports) return kind == TIMING and any("del [%w_]+%[", source, imports) end,
    },
    {
      changelog = "When you give an argument twice",
      programs = function(kind, source, _, now)
        if not (source:find("([%w_]+)=[^()\n]*, %1=") or source:find("enumerate%(%b[], 2, start=")) then return false end
        return kind == NO_COMPILE and now:find("got multiple values for argument", 1, true) ~= nil
          or (kind == RESULT or kind == TIMING) and now:find("error", 1, true) ~= nil
      end,
    },
    {
      changelog = "int() of a text with more than 15 digits",
      programs = function(kind, source)
        return kind == RESULT and source:find("int%([^\n]*" .. ("%d"):rep(16)) ~= nil
          or (kind == RESULT or kind == TIMING) and source:find("int%('%-?9?'[^\n]*%* %d%d") ~= nil
      end,
    },
  },
}
