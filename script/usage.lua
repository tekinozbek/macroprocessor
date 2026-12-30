-- How many Macroprocessors are running each library program: the numbers in the Library sidebar.

local library = require("script.library")

local M = {}

-- Running or waiting, and not paused.
function M.is_running(proc)
  local vm = proc and proc.vm
  return vm ~= nil and not vm.paused and (vm.status == "running" or vm.status == "waiting")
end

-- Returns { [name] = n } for the player's own programs, and the same for the Shared library of the
-- force. A program that no processor runs isn't in them. Only processors of that force count. One
-- counts for each program it imports, directly or through another import, and for the program that
-- it runs itself:
--   * the one its editor is linked to (proc.lib_name), if that has the text it runs;
--   * else every listed program with exactly that text (a copy built from a blueprint has no link to
--     a player's own program);
--   * else the linked one: it runs an older or edited version. Not when that program was only
--     loaded into the editor and never run there (proc.lib_unrun).
function M.count(processors, player_index, force_index)
  local own, shared = {}, {}
  local shelves = { [own] = library.private(player_index), [shared] = library.shared(force_index) }
  local by_text = {} -- [source] = { { counts, name }, ... }
  for counts, shelf in pairs(shelves) do
    for name, program in pairs(library.programs(shelf)) do
      local same = by_text[program.source] or {}
      by_text[program.source] = same
      same[#same + 1] = { counts, name }
    end
  end

  local last = { [own] = {}, [shared] = {} } -- the last processor counted, so none counts twice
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
        program = library.get(shelves[linked], proc.lib_name)
      end
      local same = by_text[proc.source]
      if program and (program.source == proc.source or not same and not proc.lib_unrun) then
        add(linked, proc.lib_name, proc)
      else
        for _, s in ipairs(same or {}) do add(s[1], s[2], proc) end
      end
      for key in pairs(proc.import_ids or {}) do
        local name = key:match("^shared%.(.+)$")
        if name then add(shared, name, proc)
        elseif proc.import_owner == player_index then add(own, key, proc) end
      end
    end
  end
  return own, shared
end

return M
