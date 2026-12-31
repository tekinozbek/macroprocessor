-- Undo and redo for the code editor (Factorio's text boxes have none).
--
-- A history is plain data, kept in storage while the editor is open:
--   { undo = { step, ... }, redo = { step, ... }, size = bytes in both, open = true|nil }
-- The newest step is last in both lists. A step says what changed, not the whole text:
--   at        bytes before the change
--   old, new  the text that was there, and the text that replaced it
--   short     true for a few typed or deleted characters, which join the step before (see joins)
--   tick      when it last changed
-- The editor adds fields of its own (script/gui.lua). open: the newest step can still grow.
--
-- Every program has its own history. One that isn't in the editor also has
--   text      the program's text when the player left it: what the steps fit
--   used      the tick when that was

local text_util = require("script.text")
local M = {}

M.MAX_STEPS = 500
M.MAX_SIZE = 512 * 1024 -- bytes; the newest step is kept whatever its size
M.MAX_ALL_STEPS = 2000 -- in all histories of a player; MAX_SIZE is for all of them too
M.JOIN_TICKS = 120 -- a longer break in typing starts a new step

function M.new() return { undo = {}, redo = {}, size = 0 } end

local function size_of(step) return #step.old + #step.new end

-- Can this step be added to the end of the last one? Typing goes word by word, and so does
-- deleting with Backspace or Delete. Returns the joined old and new text and where they start.
local function joined(last, step)
  if not (last.short and step.short) or step.tick - last.tick > M.JOIN_TICKS then return nil end
  if step.old == "" and last.new ~= "" and step.at == last.at + #last.new then
    if last.new:find("%s$") and not step.new:find("^%s") then return nil end -- the next word
    return last.old, last.new .. step.new, last.at
  end
  if step.new == "" and last.new == "" then
    if step.at + #step.old == last.at then return step.old .. last.old, "", step.at end -- Backspace
    if step.at == last.at then return last.old .. step.old, "", last.at end -- Delete
  end
end

-- Forget the oldest steps of a history that is too long.
local function trim(h)
  while #h.undo > 1 and (#h.undo > M.MAX_STEPS or h.size > M.MAX_SIZE) do
    h.size = h.size - size_of(table.remove(h.undo, 1))
  end
end

-- Remember that the text changed from `before` to `after`. fields: more to keep in the step; a
-- step with fields always stands alone. What was undone can't be redone any more.
function M.record(h, before, after, tick, fields)
  if before == after then return end
  local at, old, new = text_util.diff(before, after)
  for _, step in ipairs(h.redo) do h.size = h.size - size_of(step) end
  h.redo = {}
  local step = { at = at, old = old, new = new, tick = tick }
  for k, v in pairs(fields or {}) do step[k] = v end
  -- (4 bytes: one character of any kind)
  step.short = not (fields and next(fields)) and #old <= 4 and #new <= 4 and not (old .. new):find("\n", 1, true) or nil
  local last = h.open and h.undo[#h.undo]
  local j_old, j_new, j_at
  if last then j_old, j_new, j_at = joined(last, step) end
  if j_old then
    h.size = h.size - size_of(last)
    last.old, last.new, last.at, last.tick = j_old, j_new, j_at, tick
    h.size = h.size + size_of(last)
  else
    h.undo[#h.undo + 1] = step
    h.size = h.size + size_of(step)
  end
  h.open = true
  trim(h)
end

-- Undo the last step on `text`, or redo the last undone one. Returns the new text, the caret (bytes
-- before it) and the step, or nil if there is nothing to do.
function M.step(h, text, redo)
  local from, to = h.undo, h.redo
  if redo then from, to = to, from end
  local step = from[#from]
  if not step then return nil end
  local here, there = step.new, step.old
  if redo then here, there = there, here end
  if text:sub(step.at + 1, step.at + #here) ~= here then
    -- the text was changed without record(): the steps no longer fit it
    h.undo, h.redo, h.size, h.open = {}, {}, 0, nil
    return nil
  end
  from[#from] = nil
  to[#to + 1] = step
  h.open = nil
  return text:sub(1, step.at) .. there .. text:sub(step.at + #here + 1), step.at + #there, step
end

-- A copy that shares nothing that changes later.
function M.copy(h)
  local new = {}
  for k, v in pairs(h) do new[k] = v end
  for _, list in ipairs({ "undo", "redo" }) do
    new[list] = {}
    for i, step in ipairs(h[list]) do
      local s = {}
      for k, v in pairs(step) do s[k] = v end
      new[list][i] = s
    end
  end
  return new
end

-- Puts history b, which fits `text`, after history a, with a step from a.text to the text that b
-- starts from. Undo then goes back through b and on through a. fields: for that step.
function M.append(a, b, text, tick, fields)
  local start, back = text, M.copy(b)
  while #back.undo > 0 do
    start = M.step(back, start)
    if not start then b, start = M.new(), text break end -- (the steps don't fit)
  end
  for _, step in ipairs(a.redo) do a.size = a.size - size_of(step) end
  a.redo = {} -- (record() does nothing when the texts are the same)
  M.record(a, a.text, start, tick, fields)
  a.redo = b.redo
  for _, step in ipairs(b.undo) do a.undo[#a.undo + 1] = step end
  a.size = a.size + b.size
  a.text, a.open = nil, nil
  trim(a)
end

-- all: { [key] = history }. Forgets the histories that were not used for the longest time until the
-- rest is small enough, but never the one of `keep`.
function M.limit(all, keep)
  while true do
    local size, steps, oldest = 0, 0, nil
    for key, h in pairs(all) do
      size, steps = size + h.size + #(h.text or ""), steps + #h.undo + #h.redo
      if key ~= keep then
        local other = oldest and all[oldest]
        if not other or h.used < other.used or h.used == other.used and key < oldest then oldest = key end
      end
    end
    if not oldest or size <= M.MAX_SIZE and steps <= M.MAX_ALL_STEPS then return end
    all[oldest] = nil
  end
end

return M
