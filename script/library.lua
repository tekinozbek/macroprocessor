-- Program library: named programs shared by every player of a force, kept in
-- storage so they live with the map. Plain data only (multiplayer- and
-- save-safe); every function is deterministic.
--
-- storage.library[force_index] = { [name] = { source = string, by = string, tick = int } }

local text = require("script.text")

local M = {}

M.MAX_NAME = 40
M.MAX_PROGRAMS = 500

function M.init()
  storage.library = storage.library or {}
end

local function lib(force_index, create)
  M.init()
  local l = storage.library[force_index]
  if not l and create then
    l = {}
    storage.library[force_index] = l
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

-- Sorted names (case-insensitive, then exact, so the order is stable).
function M.names(force_index)
  local l = lib(force_index)
  local out = {}
  if not l then return out end
  for name in pairs(l) do out[#out + 1] = name end
  table.sort(out, function(a, b)
    local la, lb = a:lower(), b:lower()
    if la ~= lb then return la < lb end
    return a < b
  end)
  return out
end

function M.get(force_index, name)
  local l = lib(force_index)
  return l and l[name]
end

-- Returns true, or nil, error.
function M.save(force_index, name, source, by, tick)
  local clean, e = M.clean_name(name)
  if not clean then return nil, e end
  local l = lib(force_index, true)
  if not l[clean] then
    local n = 0
    for _ in pairs(l) do n = n + 1 end
    if n >= M.MAX_PROGRAMS then return nil, { "macroprocessor.lib-err-full", M.MAX_PROGRAMS } end
  end
  l[clean] = { source = source or "", by = by, tick = tick }
  return true
end

function M.delete(force_index, name)
  local l = lib(force_index)
  if not (l and l[name]) then return false end
  l[name] = nil
  return true
end

-- Returns new name, or nil, error. Refuses to replace another program.
function M.rename(force_index, old, new)
  local l = lib(force_index)
  if not (l and l[old]) then return nil, { "macroprocessor.lib-gone", tostring(old) } end
  local clean, e = M.clean_name(new)
  if not clean then return nil, e end
  if clean == old then return clean end
  if l[clean] then return nil, { "macroprocessor.lib-err-taken", clean } end
  l[clean], l[old] = l[old], nil
  return clean
end

-- Forces merging: move `from`'s programs into `to`. A name taken in `to` with
-- different text gets " (2)", " (3)" ... Returns { [old name] = new name } for those.
function M.merge(from, to)
  local renamed = {}
  local src = lib(from)
  if not src then return renamed end
  local dst = lib(to, true)
  for _, name in ipairs(M.names(from)) do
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
