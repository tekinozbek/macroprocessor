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

local text_util = require("script.text")
local M = {}

M.MAX_STEPS = 500
M.MAX_SIZE = 512 * 1024 -- bytes; the newest step is kept whatever its size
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
  while #h.undo > 1 and (#h.undo > M.MAX_STEPS or h.size > M.MAX_SIZE) do
    h.size = h.size - size_of(table.remove(h.undo, 1))
  end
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

return M
