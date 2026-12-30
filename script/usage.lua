-- How many Macroprocessors are running each library program: the numbers in the Library sidebar.

local library = require("script.library")
local packs = require("script.packs")

local M = {}

-- Running or waiting, and not paused.
function M.is_running(proc)
  local vm = proc and proc.vm
  return vm ~= nil and not vm.paused and (vm.status == "running" or vm.status == "waiting")
end

-- Returns { [name] = n } for the player's own programs, the same for the Shared library of the
-- force, and { [prefix] = { [name] = n } } for the library mods. A program that no processor runs
-- isn't in them. Only processors of that force count. One
-- counts for each program it imports, directly or through another import, and for the program that
-- it runs itself:
--   * the one its editor is linked to (proc.lib_name), if that has the text it runs;
--   * else every listed program with exactly that text (a copy built from a blueprint has no link to
--     a player's own program);
--   * else the linked one: it runs an older or edited version. Not when that program was only
--     loaded into the editor and never run there (proc.lib_unrun).
function M.count(processors, player_index, force_index)
  local own, shared, by_pack = {}, {}, {}
  local shelves = { [own] = library.private(player_index), [shared] = library.shared(force_index) }
  for _, prefix in ipairs(packs.prefixes()) do
    by_pack[prefix] = {}
    shelves[by_pack[prefix]] = library.pack(prefix)
  end
  local by_text = {} -- [source] = { { counts, name }, ... }
  for counts, shelf in pairs(shelves) do
    for name, program in pairs(library.programs(shelf)) do
      local same = by_text[program.source] or {}
      by_text[program.source] = same
      same[#same + 1] = { counts, name }
    end
  end

  local last = {} -- the last processor counted, so none counts twice
  for counts in pairs(shelves) do last[counts] = {} end
  local function add(counts, name, proc)
    if last[counts][name] == proc then return end
    last[counts][name] = proc
    counts[name] = (counts[name] or 0) + 1
  end

  for _, proc in pairs(processors) do
    if M.is_running(proc) and proc.entity.valid and proc.entity.force.index == force_index then
      local linked, program
      if proc.lib_name and (not proc.lib_private or proc.lib_owner == player_index) then
        linked = proc.lib_private and own or shared
        if proc.lib_pack then linked = by_pack[proc.lib_pack] end -- (nil: the mod was removed)
        program = linked and library.get(shelves[linked], proc.lib_name)
      end
      local same = by_text[proc.source]
      if program and (program.source == proc.source or not same and not proc.lib_unrun) then
        add(linked, proc.lib_name, proc)
      else
        for _, s in ipairs(same or {}) do add(s[1], s[2], proc) end
      end
      for key in pairs(proc.import_ids or {}) do
        local from, name = key:match("^([%a_][%w_]*)%.(.+)$")
        if from == "shared" then add(shared, name, proc)
        elseif from then
          if by_pack[from] and library.get(shelves[by_pack[from]], name) then add(by_pack[from], name, proc) end
        elseif proc.import_owner == player_index then add(own, key, proc) end
      end
    end
  end
  return own, shared, by_pack
end

return M
