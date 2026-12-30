-- Draws the text of display() above a processor while Alt-mode is on (world=), and puts it on the map as
-- a map tag of the processor's force (tag=), so the game's own Tags option in the map view shows and
-- hides it.
local signals = require("script.signals")
local M = {}

-- The texts it shows now, above it and on the map. nil: none. (On proc itself: from the console, while
-- there is no program.)
local function texts(proc)
  local from = proc.vm or proc
  return from.display, from.display_map
end

-- Does it show something else than what is drawn? (asked for every processor on every tick)
function M.changed(proc)
  local from = proc.vm or proc
  return from.display ~= proc.display_drawn or from.display_map ~= proc.display_tagged
end

-- The game can't break lines in a drawn text or in a map tag.
local function one_line(text)
  return (text:gsub("\n+$", ""):gsub("\n", " | "))
end

-- [iron-plate] in a text is drawn as an icon. The names are those of input["..."], but not the short
-- ones for letters and digits: display([5]) shows [5]. Anything else in brackets stays, so the game's
-- own tags work too, like [item=iron-plate] or [color=red].
local SPRITE_TYPE = { virtual = "virtual-signal" }
local function with_icons(text)
  return (text:gsub("%[([^%[%]\n=]+)%]", function(name)
    local key, sig
    if #name > 1 then key, sig = signals.resolve(name) end
    if not key then return nil end
    local path = (SPRITE_TYPE[sig.type] or sig.type) .. "/" .. sig.name
    return helpers.is_valid_sprite_path(path) and "[img=" .. path .. "]" or nil
  end))
end

-- (rich text is slower to draw, so only texts that need it have it)
local function is_rich(text) return text:find("%[[%w%.%-]+=") ~= nil end

-- The game's own floating texts grow with the interface scale of the player, but drawn texts don't.
-- So players with different interface scales get their own render objects.
-- Returns { { scale, players }, ... }. players: a list of indices, nil for everyone.
local function viewers()
  local groups, by_scale = {}, {}
  for i, player in pairs(game.players) do
    local scale = player.display_scale
    local group = by_scale[scale]
    if not group then
      group = { scale = scale, players = {} }
      by_scale[scale] = group
      groups[#groups + 1] = group
    end
    group.players[#group.players + 1] = i
  end
  if not groups[1] then return { { scale = 1 } } end
  if not groups[2] then groups[1].players = nil end
  return groups
end

local function remove_drawn(proc)
  for _, id in ipairs(proc.display_ids or {}) do
    local object = rendering.get_object_by_id(id)
    if object then object.destroy() end
  end
  proc.display_ids = nil
end

-- Writes the text to the objects that are there. Returns false if some are missing.
local function rewrite(proc, text, groups)
  local ids = proc.display_ids or {}
  if #ids ~= #groups then return false end
  for _, id in ipairs(ids) do
    local object = rendering.get_object_by_id(id)
    if not object then return false end
    object.text, object.use_rich_text = text, is_rich(text)
  end
  return true
end

local function draw(proc, text, groups)
  remove_drawn(proc)
  local ids = {}
  for i, group in ipairs(groups) do
    ids[i] = rendering.draw_text({
      text = text,
      use_rich_text = is_rich(text),
      surface = proc.entity.surface,
      target = { entity = proc.entity, offset = { 0, -1.1 } },
      color = { 1, 1, 1 },
      alignment = "center",
      vertical_alignment = "bottom",
      scale = group.scale,
      scale_with_zoom = true, -- the same size on the screen at every zoom, like the floating texts
      only_in_alt_mode = true,
      players = group.players,
    }).id
  end
  proc.display_ids = ids
end

-- The map tag goes when the processor does (control.lua: on_destroyed) or shows nothing.
function M.remove_tag(proc)
  local tag = proc.display_tag
  if tag and tag.valid then tag.destroy() end
  proc.display_tag = nil
end

-- (nil where the map isn't charted yet: retry_tags)
local function write_tag(proc, text)
  local tag = proc.display_tag
  if tag and tag.valid then
    if tag.text ~= text then tag.text = text end
  else
    local entity = proc.entity
    proc.display_tag = entity.force.add_chart_tag(entity.surface, { position = entity.position, text = text })
  end
end

local function for_drawing(text) return text and with_icons(one_line(text)) end

-- Call it when M.changed(proc). groups: what the last call in this tick returned, so that the players
-- are looked up only once. again: draw the text above it anew, for other viewers.
function M.update(proc, groups, again)
  local world, map = texts(proc)
  local text = for_drawing(world)
  if not text then
    remove_drawn(proc)
  elseif again or world ~= proc.display_drawn then
    groups = groups or viewers()
    if again or not rewrite(proc, text, groups) then draw(proc, text, groups) end
  end
  if not map then
    M.remove_tag(proc)
  elseif map ~= proc.display_tagged then
    write_tag(proc, for_drawing(map))
  end
  proc.display_drawn, proc.display_tagged = world, map
  return groups
end

-- After a change to the players, or to a player's interface scale.
function M.refresh()
  local groups
  for _, proc in pairs(storage.processors) do
    if proc.display_drawn and proc.entity.valid then groups = M.update(proc, groups, true) end
  end
end

-- A map tag belongs to a force: after a merge, the processors that changed theirs get a new one.
function M.forces_merged(event)
  for _, proc in pairs(storage.processors) do
    if proc.display_tagged and proc.entity.valid and proc.entity.force.index == event.destination.index then
      local tag = proc.display_tag
      if not (tag and tag.valid and tag.force.index == event.destination.index) then
        M.remove_tag(proc)
        write_tag(proc, for_drawing(proc.display_tagged))
      end
    end
  end
end

-- Tags that couldn't be made because the map wasn't charted there. A tag that a player deleted
-- (it is there, but not valid) comes back only with the next new text.
function M.retry_tags()
  for _, proc in pairs(storage.processors) do
    if proc.display_tagged and not proc.display_tag and proc.entity.valid then
      write_tag(proc, for_drawing(proc.display_tagged))
    end
  end
end

return M
