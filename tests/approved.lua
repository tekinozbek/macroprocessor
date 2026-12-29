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

return {
}
