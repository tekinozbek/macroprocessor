-- Resolve "[type:]name[@quality]" signal strings against loaded prototypes.
-- Control stage only (uses the `prototypes` global).

local M = {}

local ORDER = { "item", "fluid", "virtual", "entity", "recipe", "space-location", "asteroid-chunk", "quality" }
local PROTO = {
  item = "item", fluid = "fluid", virtual = "virtual_signal", entity = "entity", recipe = "recipe",
  ["space-location"] = "space_location", ["asteroid-chunk"] = "asteroid_chunk", quality = "quality",
}
local WILDCARDS = { ["signal-each"] = true, ["signal-anything"] = true, ["signal-everything"] = true }

local function exists(typ, name)
  local group = prototypes[PROTO[typ]]
  return group ~= nil and group[name] ~= nil
end

local function look_up(s)
  local body, quality = s:match("^(.*)@([^@]*)$")
  if not body then body = s end
  if quality == "" then return nil, "empty quality in signal '" .. s .. "'" end
  quality = quality or "normal"
  if not prototypes.quality[quality] then
    return nil, "unknown quality '" .. quality .. "' in signal '" .. s .. "'"
  end

  local typ, name = body:match("^([%a%-]+):(.+)$")
  if typ then
    if not PROTO[typ] then return nil, "unknown signal type '" .. typ .. "'" end
    if not exists(typ, name) then return nil, "unknown " .. typ .. " signal '" .. name .. "'" end
  else
    name = body
    -- "A" / "7": the virtual letter or digit, as in input.A (help(input))
    if name:match("^[A-Z0-9]$") and exists("virtual", "signal-" .. name) then name = "signal-" .. name end
    for _, t in ipairs(ORDER) do
      if exists(t, name) then typ = t break end
    end
    if not typ then return nil, "unknown signal '" .. name .. "'" end
  end
  if typ == "virtual" and WILDCARDS[name] then
    return nil, "the wildcard signal '" .. name .. "' can't be read or written (ANY_SIGNAL and EVERY_SIGNAL"
      .. " only work in the event waits, see help(events))"
  end
  return typ .. ":" .. name .. "@" .. quality, { type = typ, name = name, quality = quality }
end

-- Returns key, SignalID  or  nil, error message.
-- Names that exist are remembered: a program that builds names looks them up again and again.
-- Not saved, and prototypes can't change while the game runs. The SignalID is a new table each
-- time, because programs keep it in storage.
local found = {}
function M.resolve(s)
  local f = found[s]
  if not f then
    local key, sig = look_up(s)
    if not key then return nil, sig end
    f = { key = key, type = sig.type, name = sig.name, quality = sig.quality }
    found[s] = f
  end
  return f.key, { type = f.type, name = f.name, quality = f.quality }
end

-- A quality's level (normal 0, uncommon 1, rare 2, epic 3, legendary 5 in the base game),
-- or nil if there is no such quality. w.quality(op, name) orders qualities by it.
function M.quality_level(name)
  local q = prototypes.quality[name]
  return q and q.level
end

-- Shortest name that resolves back to the same signal: "iron-plate", "signal-A",
-- "water", "recipe:iron-plate", "iron-plate@rare". Pure function of prototypes.
local short_cache = {}
function M.name_of(key, sig)
  local cached = short_cache[key]
  if cached then return cached end
  local quality = (sig and sig.quality) or key:match("@([^@]+)$") or "normal"
  local typ = (sig and sig.type) or key:match("^([^:]+):") or "item"
  local name = (sig and sig.name) or key:match("^[^:]+:(.+)@[^@]+$")
  local suffix = quality ~= "normal" and ("@" .. quality) or ""
  local candidate = name .. suffix
  local k2 = M.resolve(candidate)
  if k2 ~= key then candidate = typ .. ":" .. name .. suffix end
  short_cache[key] = candidate
  return candidate
end

return M
