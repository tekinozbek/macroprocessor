-- Minimal code editor: source text box, Run / Stop, status line and log.
-- Open editors: storage.open_guis[player_index] = unit_number

local vm_mod = require("script.vm")
local signals = require("script.signals")
local M = {}

local FRAME = "macroprocessor_editor"

local function find(frame, name)
  local function walk(el)
    if el.name == name then return el end
    for _, c in pairs(el.children) do
      local r = walk(c)
      if r then return r end
    end
  end
  return walk(frame)
end

function M.get_frame(player)
  local f = player.gui.screen[FRAME]
  if f and f.valid then return f end
end

function M.close(player)
  local frame = M.get_frame(player)
  if frame then frame.destroy() end
  storage.open_guis[player.index] = nil
  if storage.editor_prev then storage.editor_prev[player.index] = nil end
  if storage.console_follow then storage.console_follow[player.index] = nil end
end

function M.open(player, unit, proc)
  M.close(player)
  local frame = player.gui.screen.add({ type = "frame", name = FRAME, direction = "vertical" })
  frame.tags = { mp_unit = unit }

  local bar = frame.add({ type = "flow", direction = "horizontal" })
  bar.drag_target = frame
  bar.style.horizontal_spacing = 8
  bar.add({ type = "label", caption = { "entity-name.macroprocessor" }, style = "frame_title", ignored_by_interaction = true })
  local drag = bar.add({ type = "empty-widget", style = "draggable_space_header", ignored_by_interaction = true })
  drag.style.height = 24
  drag.style.horizontally_stretchable = true
  bar.add({
    type = "sprite-button", style = "frame_action_button", sprite = "utility/close",
    tags = { mp_action = "close" }, tooltip = { "gui.close-instruction" },
  })

  local inner = frame.add({ type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical" })
  local code = inner.add({ type = "text-box", name = "mp_code", text = proc.draft or proc.source or "", style = "macroprocessor_code_textbox" })
  code.word_wrap = false

  local row = inner.add({ type = "flow", direction = "horizontal" })
  row.style.vertical_align = "center"
  row.style.top_margin = 8
  row.add({ type = "button", caption = { "macroprocessor.run" }, style = "green_button", tags = { mp_action = "run" },
    tooltip = { "macroprocessor.run-tooltip" } })
  row.add({ type = "button", caption = { "macroprocessor.stop" }, style = "red_button", tags = { mp_action = "stop" } })
  local status = row.add({ type = "label", name = "mp_status" })
  status.style.left_margin = 8
  status.style.single_line = false
  status.style.maximal_width = 340
  local gap = row.add({ type = "empty-widget" })
  gap.style.horizontally_stretchable = true
  row.add({ type = "button", name = "mp_scroll_end", caption = { "macroprocessor.scroll-to-end" },
    tags = { mp_action = "scroll_end" },
    tooltip = { "macroprocessor.scroll-to-end-tooltip" } })

  local head = inner.add({ type = "flow", direction = "horizontal" })
  head.style.vertical_align = "center"
  head.style.top_margin = 8
  head.style.bottom_margin = 4
  head.add({ type = "label", caption = { "macroprocessor.console" }, style = "caption_label" })
  local log = inner.add({ type = "scroll-pane", name = "mp_log", style = "macroprocessor_log_pane",
    horizontal_scroll_policy = "auto", vertical_scroll_policy = "auto-and-reserve-space" })
  storage.console_follow = storage.console_follow or {}
  storage.console_follow[player.index] = true
  local cmd = inner.add({ type = "textfield", name = "mp_console_input", style = "macroprocessor_console_textfield",
    tooltip = { "macroprocessor.console-tooltip" } })
  cmd.style.top_margin = 4

  frame.force_auto_center()
  player.opened = frame
  storage.open_guis[player.index] = unit
  storage.editor_prev = storage.editor_prev or {}
  storage.editor_prev[player.index] = code.text
  M.refresh(player, proc)
  M.request_scroll(player)
  code.focus()
end

function M.status_text(proc)
  if proc.compile_error then
    return "[color=red]Compile error: " .. proc.compile_error .. "[/color]"
  end
  local vm = proc.vm
  if not vm then return "No program. Write code and press Run." end
  local s = vm.status
  local text
  if s == "running" then
    text = "[color=green]Running[/color]"
  elseif s == "waiting" then
    if vm.wait then
      text = "[color=green]Running[/color] (waiting for " .. vm_mod.describe_wait(vm.wait, signals.name_of) .. ")"
    elseif vm.until_wait then
      text = "[color=green]Running[/color] (in wait_until)"
    else
      text = "[color=green]Running[/color] (waiting until tick " .. tostring(vm.wake_tick) .. ")"
    end
  elseif s == "halted" then
    text = "Halted"
  elseif s == "error" then
    text = "[color=red]Error: " .. tostring(vm.error) .. "[/color]"
  else
    text = s
  end
  if proc.no_power and (s == "running" or s == "waiting") then
    text = text .. " [color=yellow](no power)[/color]"
  end
  return text
end

function M.refresh(player, proc)
  local frame = M.get_frame(player)
  if not frame then return end
  local status = find(frame, "mp_status")
  if status then status.caption = M.status_text(proc) end
  local log = find(frame, "mp_log")
  if log then M.render_console(player, log, M.console_lines(proc)) end
  local btn = find(frame, "mp_scroll_end")
  if btn then btn.toggled = M.following(player) end
  -- while following, keep pinning the view to the bottom; a single scroll can
  -- land short if the pane hadn't finished laying out new rows
  if M.following(player) then M.request_scroll(player) end
end

-- Appends new lines as labels; rebuilds only after cls() or a different log.
function M.render_console(player, pane, lines)
  local seq, clears, edits = lines.seq or 0, lines.clears or 0, lines.edits or 0
  local t = pane.tags or {}
  if t.seq == seq and t.clears == clears and t.n == #lines and (t.edits or 0) == edits then return end
  local children = {}
  for i, c in ipairs(pane.children) do children[i] = c end
  local fresh = t.clears ~= clears or t.seq == nil or seq < t.seq or (t.edits or 0) ~= edits
  local added = fresh and #lines or math.min(seq - t.seq, #lines)
  if fresh then
    pane.clear()
    children = {}
  end
  for i = #lines - added + 1, #lines do
    local text = lines[i]
    pane.add({ type = "label", caption = text ~= "" and text or " ", style = "macroprocessor_log_line",
      ignored_by_interaction = true })
  end
  -- drop lines trimmed off the front of the log
  local extra = #children + added - #lines
  for i = 1, extra do children[i].destroy() end
  pane.tags = { seq = seq, clears = clears, n = #lines, edits = edits }
  if added > 0 and M.following(player) then M.request_scroll(player) end
end

-- Following = keep jumping to the newest line. On when the editor opens; the
-- Scroll to end button toggles it. (Factorio can't report scrolling, so the mod
-- can't switch it off by itself when you scroll up.)
function M.following(player)
  return storage.console_follow and storage.console_follow[player.index] or false
end

function M.set_following(player, on)
  storage.console_follow = storage.console_follow or {}
  storage.console_follow[player.index] = on or nil
  local frame = M.get_frame(player)
  local btn = frame and find(frame, "mp_scroll_end")
  if btn then btn.toggled = on and true or false end
  if on then M.request_scroll(player) end
end

-- "Scroll to end": scroll_to_bottom() right after the text changes uses the old
-- layout and lands short, so it runs on the next tick instead (see run_pending_scrolls).
function M.request_scroll(player)
  storage.pending_scroll = storage.pending_scroll or {}
  storage.pending_scroll[player.index] = game.tick + 1
end

function M.run_pending_scrolls(tick)
  local pending = storage.pending_scroll
  if not (pending and next(pending)) then return end
  for index, at in pairs(pending) do
    if tick >= at then
      pending[index] = nil
      local player = game.get_player(index)
      local frame = player and M.get_frame(player)
      local log = frame and find(frame, "mp_log")
      if log then log.scroll_to_bottom() end
    end
  end
end

function M.source_text(player)
  local frame = M.get_frame(player)
  if not frame then return nil end
  local code = find(frame, "mp_code")
  return code and code.text
end

-- Lines shown in the console: the program's log, or the standalone console log
-- when there is no compiled program.
function M.console_lines(proc)
  if proc.vm then return proc.vm.log end
  proc.console = proc.console or {}
  return proc.console
end

---------------------------------------------------------------------------
-- Editor helpers: auto-indent on Enter, tabs -> 4 spaces, smart backspace.
-- Factorio has no caret API beyond select(), so we diff against the previous
-- text to find where the edit happened.
---------------------------------------------------------------------------

local INDENT = "    "

local function common_prefix(a, b)
  local n = math.min(#a, #b)
  local i = 0
  while i < n and a:byte(i + 1) == b:byte(i + 1) do i = i + 1 end
  return i
end

local function common_suffix(a, b, limit)
  local i = 0
  while i < limit and a:byte(#a - i) == b:byte(#b - i) do i = i + 1 end
  return i
end

-- Returns new_text, caret (characters before the caret) or nil if no change.
function M.edit_assist(old, new)
  local pre = common_prefix(old, new)
  local suf = common_suffix(old, new, math.min(#old, #new) - pre)
  local inserted = new:sub(pre + 1, #new - suf)
  local removed = old:sub(pre + 1, #old - suf)

  if inserted:find("\t", 1, true) then
    local fixed = inserted:gsub("\t", INDENT)
    return new:sub(1, pre) .. fixed .. new:sub(#new - suf + 1), pre + #fixed
  end

  if inserted == "\n" and removed == "" then
    -- Enter in a run of newlines is ambiguous; assume it was pressed at the end of the earlier line.
    while pre > 0 and new:byte(pre) == 10 do pre = pre - 1 end
    local line_start = pre
    while line_start > 0 and new:byte(line_start) ~= 10 do line_start = line_start - 1 end
    local prev_line = new:sub(line_start + 1, pre)
    local indent = prev_line:match("^ *")
    local code = prev_line:gsub("#.*$", ""):gsub("%s+$", "")
    if code:sub(-1) == ":" then indent = indent .. INDENT end
    if indent == "" then return nil end
    return new:sub(1, pre + 1) .. indent .. new:sub(pre + 2), pre + 1 + #indent
  end

  if removed == " " and inserted == "" then
    -- backspace inside leading indentation removes back to the previous indent stop
    local line_start = pre
    while line_start > 0 and new:byte(line_start) ~= 10 do line_start = line_start - 1 end
    local before = new:sub(line_start + 1, pre)
    if before:match("^ *$") and #before > 0 then
      local target = math.floor(#before / 4) * 4
      if target < #before then
        return new:sub(1, line_start + target) .. new:sub(pre + 1), line_start + target
      end
    end
  end
  return nil
end

function M.on_text_changed(player, element)
  storage.editor_prev = storage.editor_prev or {}
  local old = storage.editor_prev[player.index] or ""
  local text, caret = M.edit_assist(old, element.text)
  if text then
    element.text = text
    element.select(caret + 1, caret)
  end
  storage.editor_prev[player.index] = element.text
end

M.FRAME = FRAME
return M
