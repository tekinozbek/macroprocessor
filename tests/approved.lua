-- Differences from the last release that are wanted. tests/releases.lua fails on any other one.
--
-- A difference here means some player's program does something else after the update, or restarts. Ask
-- first (CLAUDE.md, rule 8) and write it in the changelog. Each entry is under the release it differs
-- from, so after the next release it no longer applies and can go.
--
--   changelog   the words of changelog.txt that tell players about it
--   programs    function(kind, source, before, now): is it about this program? kind is "doesn't compile
--               any more", "the bytecode is different, so running programs restart", "its code
--               belongs to other lines", "the result is different" or "it takes other steps or ticks"
--   saves       function(name, before, now): the same for a program of tests/programs.lua in a save
-- Keep them narrow: match the programs that have to change, and nothing else.
local RESULT, TIMING = "the result is different", "it takes other steps or ticks"

return {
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
