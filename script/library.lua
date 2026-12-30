-- Program library, kept in storage so it lives with the map. Plain data only
-- (multiplayer- and save-safe); every function is deterministic.
--
-- Two kinds of library ("shelves"):
--   storage.library[force_index]          the force's Shared library: everyone on the force
--   storage.private_library[player_index] a player's own programs (My programs)
--     = { [name] = { source = string, by = string, tick = int, history = string|nil } }
-- And one that isn't in the save and can't change: the programs of a library mod (script/packs.lua).
-- history: its texts that were in a blueprint book (script/blueprints.lua).
--
-- A shelf is { shared = true, index = force_index }, { index = player_index } or { pack = prefix }
-- (M.shared / M.private / M.pack). Before private libraries existed, the force library
-- was the only one; it is the Shared library now, so nothing moved.

local text = require("script.text")
local packs = require("script.packs")

local M = {}

M.MAX_NAME = 40
M.MAX_PROGRAMS = 500

function M.init()
  storage.library = storage.library or {}
  storage.private_library = storage.private_library or {}
end

function M.shared(force_index) return { shared = true, index = force_index } end
function M.private(player_index) return { index = player_index } end
function M.pack(prefix) return { pack = prefix } end

-- The shelf that the editor calls `shared`: false = the player's own programs, true = the Shared
-- library, a string = the library mod with that prefix.
function M.shelf_of(player, shared)
  if type(shared) == "string" then return M.pack(shared) end
  if shared then return M.shared(player.force.index) end
  return M.private(player.index)
end

local function lib(shelf, create)
  if shelf.pack then
    assert(not create, "the programs of a library mod can't be changed")
    return packs.programs(shelf.pack)
  end
  M.init()
  local root = shelf.shared and storage.library or storage.private_library
  local l = root[shelf.index]
  if not l and create then
    l = {}
    root[shelf.index] = l
  end
  return l
end

-- Errors are LocalisedStrings (locale/en/locale.cfg, [macroprocessor] lib-err-*).

-- Trimmed, length-checked name, or nil, error.
function M.clean_name(name)
  name = text.trim(tostring(name or "")):gsub("[\r\n\t]", " ")
  if name == "" then return nil, { "macroprocessor.lib-err-no-name" } end
  if #name > M.MAX_NAME then return nil, { "macroprocessor.lib-err-too-long", M.MAX_NAME } end
  -- names are shown in labels, where [img=...] and the like would be drawn as rich text
  if name:find("[%[%]]") then return nil, { "macroprocessor.lib-err-brackets" } end
  return name
end

-- Sorts names (case-insensitive, then exact, so the order is stable) and returns them.
function M.sort(names)
  table.sort(names, function(a, b)
    local la, lb = a:lower(), b:lower()
    if la ~= lb then return la < lb end
    return a < b
  end)
  return names
end

function M.names(shelf)
  local out = {}
  for name in pairs(lib(shelf) or {}) do out[#out + 1] = name end
  return M.sort(out)
end

function M.get(shelf, name)
  local l = lib(shelf)
  return l and name and l[name]
end

-- { [name] = program } of a shelf, to look through (not to change).
function M.programs(shelf) return lib(shelf) or {} end

local function count(l)
  local n = 0
  for _ in pairs(l) do n = n + 1 end
  return n
end

-- Returns true, or nil, error.
function M.save(shelf, name, source, by, tick)
  local clean, e = M.clean_name(name)
  if not clean then return nil, e end
  local l = lib(shelf, true)
  if not l[clean] and count(l) >= M.MAX_PROGRAMS then
    return nil, { "macroprocessor.lib-err-full", M.MAX_PROGRAMS }
  end
  l[clean] = { source = source or "", by = by, tick = tick, history = l[clean] and l[clean].history }
  return true
end

function M.delete(shelf, name)
  local l = lib(shelf)
  if not (l and l[name]) then return false end
  l[name] = nil
  return true
end

-- Returns new name, or nil, error. Refuses to replace another program.
function M.rename(shelf, old, new)
  local l = lib(shelf)
  if not (l and l[old]) then return nil, { "macroprocessor.lib-gone", tostring(old) } end
  local clean, e = M.clean_name(new)
  if not clean then return nil, e end
  if clean == old then return clean end
  if l[clean] then return nil, { "macroprocessor.lib-err-taken", clean } end
  l[clean], l[old] = l[old], nil
  return clean
end

-- Move a program to another shelf (Share: My programs -> Shared library).
-- Returns true, or nil, error. Refuses to replace a program there.
function M.move(from, to, name)
  local src = lib(from)
  local p = src and src[name]
  if not p then return nil, { "macroprocessor.lib-gone", tostring(name) } end
  local dst = lib(to, true)
  if dst[name] then return nil, { "macroprocessor.lib-err-shared-taken", name } end
  if count(dst) >= M.MAX_PROGRAMS then return nil, { "macroprocessor.lib-err-full", M.MAX_PROGRAMS } end
  dst[name], src[name] = p, nil
  return true
end

-- A player left for good: their own programs go with them.
function M.forget_player(player_index)
  M.init()
  storage.private_library[player_index] = nil
end

-- Forces merging: move `from`'s shared programs into `to`. A name taken in `to`
-- with different text gets " (2)", " (3)" ... Returns { [old name] = new name } for those.
function M.merge(from, to)
  local renamed = {}
  local src = lib(M.shared(from))
  if not src then return renamed end
  local dst = lib(M.shared(to), true)
  for _, name in ipairs(M.names(M.shared(from))) do
    local p = src[name]
    local target = name
    local i = 2
    while dst[target] and dst[target].source ~= p.source do
      local suffix = " (" .. i .. ")"
      target = name:sub(1, M.MAX_NAME - #suffix) .. suffix -- stays within the name length limit
      i = i + 1
    end
    dst[target] = p
    if target ~= name then renamed[name] = target end
  end
  storage.library[from] = nil
  return renamed
end

return M
