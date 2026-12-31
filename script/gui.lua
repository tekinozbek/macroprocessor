-- Code editor: Library sidebar, source text box with line numbers,
-- Run / Pause / Stop / Reset, status line and console.
-- Open editors: storage.open_guis[player_index] = unit_number

local vm_mod = require("script.vm")
local compiler = require("script.compiler")
local signals = require("script.signals")
local library = require("script.library")
local packs = require("script.packs")
local V = require("script.values")
local cost = require("script.cost")
local text_util = require("script.text")
local undo = require("script.undo")
local usage = require("script.usage")
local blueprints = require("script.blueprints")
local M = {}

local FRAME = "macroprocessor_editor"
local SAVE_FRAME = "macroprocessor_save" -- the question about unsaved code
local GUTTER_WIDTH, GUTTER_TOP = 52, 4
-- The Library sidebar and the Debug pane. With them the window is 1336 px wide, like a train stop's:
-- 12 + 260 + 8 + (12 + 752 + 12) + 8 + 260 + 12
local SIDEBAR_WIDTH = 260
local DEBUG_WIDTH = SIDEBAR_WIDTH
local LINE_HEIGHT, CHAR_WIDTH -- set below
local icon_button, el_, record_undo, undo_history -- defined below

-- Found elements are remembered per player, so the refresh every few ticks doesn't
-- walk the whole tree again. Only a lookup cache: not saved, and an invalid or
-- renamed element is searched for again.
local find_cache = {}

local function find(frame, name)
  local c = find_cache[frame.player_index]
  if not (c and c.frame.valid and c.frame == frame) then
    c = { frame = frame, els = {} }
    find_cache[frame.player_index] = c
  end
  local el = c.els[name]
  if el and el.valid and el.name == name then return el end
  local function walk(e)
    if e.name == name then return e end
    for _, ch in pairs(e.children) do
      local r = walk(ch)
      if r then return r end
    end
  end
  el = walk(frame)
  c.els[name] = el
  return el
end

function M.get_frame(player)
  local f = player.gui.screen[FRAME]
  if f and f.valid then return f end
end

-- The window that asks about unsaved code before the editor closes (after = "close") or starts an
-- empty program (after = "new"), loads another (after = "load"), copies one from My blueprints and loads it
-- (after = "copy") or puts the book in the player's hand (after = "book"). While it is there, the editor's buttons do nothing.
local function save_frame(player)
  local f = player.gui.screen[SAVE_FRAME]
  if f and f.valid then return f end
end

-- What the open question is about (see above), or nil when there is none. For "load" and "copy"
-- also the program to load: name, shared.
function M.question(player)
  local f = save_frame(player)
  if not f then return nil end
  local t = f.tags
  return t.after, t.load_name, t.load_shared or false
end

function M.close_question(player)
  local f = save_frame(player)
  if not f then return end
  f.tags = {} -- (the game may report it closed: that is not the player's answer)
  f.destroy()
end

-- name: the program that Save writes to. nil: it asks for a name in the player's own list.
-- load_name, load_shared: the program to load (after = "load" or "copy").
function M.ask_save(player, after, name, load_name, load_shared)
  M.close_question(player)
  local f = player.gui.screen.add({ type = "frame", name = SAVE_FRAME, direction = "vertical",
    caption = { "macroprocessor.ask-title" } })
  f.tags = { after = after, load_name = load_name, load_shared = load_shared or nil }
  local body = f.add({ type = "frame", name = "mp_ask_body", style = "inside_shallow_frame_with_padding",
    direction = "vertical" })
  local function label(caption, element_name)
    local l = body.add({ type = "label", name = element_name, caption = caption })
    l.style.single_line = false
    l.style.maximal_width = 400
    return l
  end
  label(name and { "macroprocessor.ask-save", name } or { "macroprocessor.ask-save-as" })
  local field
  if not name then
    field = body.add({ type = "textfield", name = "mp_ask_name", tooltip = { "macroprocessor.lib-name-tooltip" } })
    field.style.width = 400
    field.style.top_margin = 12
  end
  local current, shared = M.library_current(player)
  local note
  if after == "close" or after == "book" then
    note = label({ "macroprocessor.ask-close-note" })
  elseif after == "new" and not current or current and current == load_name and shared == (load_shared or false) then
    note = label({ "macroprocessor.ask-new-note" }) -- (Undo works right there)
  elseif current then
    note = label({ "macroprocessor.ask-changes-note", current })
  else
    note = label({ "macroprocessor.ask-code-note" })
  end
  note.style.top_margin = name and 20 or 12 -- (20: an empty line)
  local problem = label("", "mp_ask_problem")
  problem.style.top_margin = 12
  problem.style.font_color = { 255, 142, 142 }
  problem.visible = false
  local row = f.add({ type = "flow", direction = "horizontal", style = "dialog_buttons_horizontal_flow" })
  row.add({ type = "button", style = "back_button", caption = { "macroprocessor.ask-cancel" },
    tags = { mp_action = "ask_cancel" } })
  local gap = row.add({ type = "empty-widget" })
  gap.style.horizontally_stretchable = true
  row.add({ type = "button", style = "dialog_button", caption = { "macroprocessor.ask-discard" },
    tags = { mp_action = "ask_discard" } })
  row.add({ type = "button", style = "confirm_button", caption = { "macroprocessor.lib-save" },
    tags = { mp_action = "ask_save" } })
  f.force_auto_center()
  player.opened = f -- so that Escape goes to the question
  if field then field.focus() end
end

function M.question_to_front(player)
  local f = save_frame(player)
  if f then f.bring_to_front() end
end

-- The name typed in the question (nil: it has no name field), and the name that a second Save overwrites.
function M.question_name(player)
  local f = save_frame(player)
  local field = f and f.mp_ask_body.mp_ask_name
  if field then return field.text, field.tags.armed end
end

function M.arm_question(player, name)
  local f = save_frame(player)
  local field = f and f.mp_ask_body.mp_ask_name
  if field then field.tags = { armed = name } end
end

-- Did the player change the text since they opened the editor?
function M.typed(player)
  return storage.editor_typed and storage.editor_typed[player.index] or false
end
local function note_typed(player)
  storage.editor_typed = storage.editor_typed or {}
  storage.editor_typed[player.index] = true
end

-- Makes the editor the open window again, after a question.
function M.back_to_editor(player)
  local frame = M.get_frame(player)
  if not frame then return end
  if player.opened ~= frame then player.opened = frame end -- (writing it again could close it)
  local code = find(frame, "mp_code")
  if code then code.focus() end
end

function M.close(player)
  M.close_question(player)
  if storage.editor_typed then storage.editor_typed[player.index] = nil end
  local frame = M.get_frame(player)
  if frame then frame.destroy() end
  storage.open_guis[player.index] = nil
  if storage.editor_prev then storage.editor_prev[player.index] = nil end
  if storage.editor_shown then storage.editor_shown[player.index] = nil end
  if storage.blueprint_programs then storage.blueprint_programs[player.index] = nil end
  if storage.editor_undo then storage.editor_undo[player.index] = nil end
  if storage.console_follow then storage.console_follow[player.index] = nil end
  if storage.pending_editor_scroll then storage.pending_editor_scroll[player.index] = nil end
  M.drop_scroll(player)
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

  local body = frame.add({ type = "flow", direction = "horizontal" })
  body.style.horizontal_spacing = 8
  M.build_sidebar(body, player)
  local inner = body.add({ type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical" })
  -- as wide as the editor: a long note or name is cut short (full text in its tooltip)
  -- instead of widening the column
  local phead = inner.add({ type = "flow", direction = "horizontal" })
  phead.style.vertical_align = "center"
  phead.style.bottom_margin = 4
  phead.style.width = M.VIEW_W
  local ptitle = phead.add({ type = "label", name = "mp_prog_title", caption = { "macroprocessor.program-untitled" },
    style = "caption_label" })
  ptitle.style.minimal_width = 0
  ptitle.style.horizontally_squashable = true
  local pgap = phead.add({ type = "empty-widget" })
  pgap.style.horizontally_stretchable = true
  -- says that the code can't be changed (see lock_code), while there is no note
  local locked = phead.add({ type = "label", name = "mp_read_only", caption = { "macroprocessor.read-only" },
    tooltip = { "macroprocessor.read-only-tooltip" } })
  locked.style.font_color = { 255, 230, 192 }
  locked.style.horizontally_squashable = true
  locked.style.minimal_width = 0
  locked.style.right_margin = 8
  locked.visible = false
  -- short notes from the Library (saved, loaded, ...) that fade after a few seconds
  local note = phead.add({ type = "label", name = "mp_note", caption = "" })
  note.style.maximal_width = 372
  note.style.minimal_width = 0
  note.style.horizontally_squashable = true
  note.style.right_margin = 8
  for _, b in ipairs({ "undo", "redo" }) do
    local btn = phead.add({ type = "sprite-button", name = "mp_" .. b, sprite = "macroprocessor-tool-" .. b,
      style = "tool_button", tags = { mp_action = b }, tooltip = { "macroprocessor." .. b .. "-tooltip" } })
    btn.style.size = 28
    btn.style.padding = 2
    btn.enabled = false
  end
  local save = phead.add({ type = "button", name = "mp_lib_save", caption = { "macroprocessor.lib-save" },
    tags = { mp_action = "lib_save" }, tooltip = { "macroprocessor.lib-save-tooltip" } })
  save.style.minimal_width = 0
  save.style.height = 28
  local deploy = phead.add({ type = "button", name = "mp_lib_deploy", caption = { "macroprocessor.lib-deploy" },
    tags = { mp_action = "lib_deploy" }, tooltip = { "macroprocessor.lib-deploy-tooltip" } })
  deploy.style.minimal_width = 0
  deploy.style.height = 28
  -- line numbers and code side by side in one scroll pane, so they scroll together
  local pane = inner.add({ type = "scroll-pane", name = "mp_editor", style = "macroprocessor_editor_pane",
    horizontal_scroll_policy = "auto", vertical_scroll_policy = "auto-and-reserve-space" })
  local erow = pane.add({ type = "flow", direction = "horizontal" })
  erow.style.horizontal_spacing = 0
  local gutter = erow.add({ type = "flow", name = "mp_gutter", direction = "vertical",
    style = "macroprocessor_gutter" })
  gutter.style.top_padding = GUTTER_TOP
  gutter.style.width = GUTTER_WIDTH
  local code = erow.add({ type = "text-box", name = "mp_code", text = proc.draft or proc.source or "",
    style = "macroprocessor_code_textbox" })
  code.word_wrap = false
  M.fit_code(code, gutter, proc)

  local row = inner.add({ type = "flow", direction = "horizontal" })
  row.style.vertical_align = "center"
  row.style.top_margin = 8
  row.style.horizontal_spacing = 4
  -- media-player controls: Run (or carry on), Pause, Stop, Reset (stop, then run),
  -- drawn with the control signals' glyphs
  for _, b in ipairs({ { "run", "tool_button_green" }, { "pause" }, { "step" }, { "stop", "tool_button_red" },
      { "reset" } }) do
    local btn = row.add({ type = "sprite-button", name = "mp_" .. b[1], sprite = "macroprocessor-media-" .. b[1],
      style = b[2] or "tool_button", tags = { mp_action = b[1] },
      tooltip = { "", "[font=default-bold]", { "macroprocessor." .. b[1] }, "[/font]\n",
        { "macroprocessor." .. b[1] .. "-tooltip" } } })
    btn.style.size = 32
    btn.style.padding = 3
  end
  -- the state (coloured, rich text) and its detail (an error message, plain text)
  local sbox = row.add({ type = "flow", direction = "vertical" })
  sbox.style.left_margin = 8
  sbox.style.vertical_spacing = 0
  local status = sbox.add({ type = "label", name = "mp_status" })
  status.style.single_line = false
  status.style.maximal_width = 540
  local detail = sbox.add({ type = "label", name = "mp_status_detail", style = "macroprocessor_status_detail" })
  detail.style.maximal_width = 540
  detail.visible = false

  local head = inner.add({ type = "flow", direction = "horizontal" })
  head.style.vertical_align = "center"
  head.style.top_margin = 8
  head.style.bottom_margin = 4
  head.add({ type = "label", caption = { "macroprocessor.console" }, style = "caption_label" })
  local log = inner.add({ type = "scroll-pane", name = "mp_log", style = "macroprocessor_log_pane",
    horizontal_scroll_policy = "auto", vertical_scroll_policy = "auto-and-reserve-space" })
  -- one read-only text box, so the text can be selected and copied (Ctrl+C). It is sized to
  -- fit its text and the pane scrolls it, since setting a text box's text resets its own scroll.
  local logtext = log.add({ type = "text-box", name = "mp_log_text", style = "macroprocessor_log_textbox" })
  logtext.read_only = true
  logtext.word_wrap = false
  storage.console_follow = storage.console_follow or {}
  storage.console_follow[player.index] = true
  -- prompt line, with the follow and clear buttons at its right end
  local prompt = inner.add({ type = "flow", direction = "horizontal" })
  prompt.style.top_margin = 4
  prompt.style.horizontal_spacing = 4
  prompt.style.vertical_align = "center"
  local cmd = prompt.add({ type = "textfield", name = "mp_console_input", style = "macroprocessor_console_textfield",
    tooltip = { "macroprocessor.console-tooltip" } })
  cmd.style.width = M.VIEW_W - 2 * (28 + 4)
  for _, b in ipairs({ { "mp_scroll_end", "follow", "scroll_end", "scroll-to-end-tooltip" },
      { "mp_clear_console", "clear", "clear_console", "clear-console-tooltip" } }) do
    local btn = prompt.add({ type = "sprite-button", name = b[1], sprite = "macroprocessor-tool-" .. b[2],
      style = "tool_button", tags = { mp_action = b[3] }, tooltip = { "macroprocessor." .. b[4] } })
    btn.style.size = 28
    btn.style.padding = 2
  end

  -- Debug pane on the right: signals and (while paused) variables
  local dside = body.add({ type = "frame", name = "mp_debug_side", style = "inside_shallow_frame_with_padding",
    direction = "vertical" })
  dside.style.width = DEBUG_WIDTH
  dside.style.vertically_stretchable = true
  dside.add({ type = "label", caption = { "macroprocessor.debug" }, style = "caption_label",
    tooltip = { "macroprocessor.debug-tooltip" } }).style.bottom_margin = 4
  local dbox = dside.add({ type = "scroll-pane", name = "mp_debug", style = "macroprocessor_debug_pane",
    horizontal_scroll_policy = "auto", vertical_scroll_policy = "auto" })
  dbox.style.horizontally_stretchable = true
  dbox.style.vertically_stretchable = true

  frame.force_auto_center()
  player.opened = frame
  storage.open_guis[player.index] = unit
  storage.editor_prev = storage.editor_prev or {}
  storage.editor_prev[player.index] = code.text
  M.refresh_library(player)
  M.refresh(player, proc)
  M.request_scroll(player)
  code.focus()
end

---------------------------------------------------------------------------
-- Line numbers. The text box is sized to fit its text, so it never scrolls by
-- itself: the scroll pane around it and the gutter does. Factorio has no
-- caret or scroll API for text boxes, so after an edit the pane is scrolled to
-- the edited line's number (see on_text_changed).
---------------------------------------------------------------------------

-- Measured in-game for the macroprocessor-mono font (size 14), in UI-scale-1
-- pixels: at scale 2 a 79-character line spans 1307 screen px, so a
-- character is 1307 / 79 / 2 = 8.27 px. The old 720 px editor fit 79 of them.
LINE_HEIGHT = 20
CHAR_WIDTH = 8.4
local SCROLLBAR = 12
local PAD_H, PAD_V = 16, 8 -- the text box's padding plus room for the caret
-- The editor shows COLUMNS characters even with its vertical scroll bar.
-- 752 = 52 + 12 + ceil(80 * 8.4) + 16; prototypes/gui.lua uses the same width.
-- That leaves 752 - 52 - 12 - 7 (left padding) = 681 px, about 82 characters.
M.COLUMNS = 80
M.VIEW_W = GUTTER_WIDTH + SCROLLBAR + math.ceil(M.COLUMNS * CHAR_WIDTH) + PAD_H
local VIEW_W, VIEW_H = M.VIEW_W, 360 -- macroprocessor_editor_pane

local function count_lines(text)
  local n, longest = 0, 0
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    n = n + 1
    local len = #line:gsub("[\128-\191]", "") -- characters, not UTF-8 bytes
    if len > longest then longest = len end
  end
  return n, longest
end

-- The processor this player's editor is open on.
local function open_proc(player)
  local unit = storage.open_guis[player.index]
  return unit and storage.processors[unit]
end

-- Gutter label i: a breakpoint dot, the current-line mark (paused / error) and the number.
local MARK_COLOR = { paused = "#ffdc5a", error = "#ff5a50" }
local function set_gutter_label(label, i, kind, bp)
  local caption = tostring(i)
  if kind then caption = "[color=" .. MARK_COLOR[kind] .. "]\226\150\182" .. caption .. "[/color]" end
  if bp then caption = "[color=#e03c3c]\226\151\143[/color]" .. caption end
  label.caption = caption
  label.tags = { mp_action = "breakpoint", line = i }
  label.tooltip = kind and { "", { "macroprocessor.marked-line-tooltip" }, "\n", { "macroprocessor.breakpoint-tooltip" } }
    or { "macroprocessor.breakpoint-tooltip" }
end

-- Size the text box to its text and give the gutter one number per line.
function M.fit_code(code, gutter, proc)
  local n, longest = count_lines(code.text)
  local h = math.max(VIEW_H - SCROLLBAR, n * LINE_HEIGHT + PAD_V)
  local w = math.max(VIEW_W - GUTTER_WIDTH - SCROLLBAR, math.ceil(longest * CHAR_WIDTH) + PAD_H)
  code.style.height = h
  code.style.width = w
  local labels = gutter.children
  local bps = proc and proc.breakpoints or {}
  n = math.min(n, compiler.MAX_LINES) -- longer text doesn't compile; no numbers for it either
  for i = #labels + 1, n do
    local l = gutter.add({ type = "label", style = "macroprocessor_gutter_label" })
    l.style.width = GUTTER_WIDTH - 6
    l.style.height = LINE_HEIGHT
    set_gutter_label(l, i, nil, bps[i])
  end
  for i = #labels, n + 1, -1 do labels[i].destroy() end
  local t = gutter.tags
  if t.mark and t.mark > n then gutter.tags = {} end
end

-- Redraw every number (after breakpoints moved).
function M.redraw_gutter(player)
  local gutter, proc = el_(player, "mp_gutter"), open_proc(player)
  if not (gutter and proc) then return end
  local t, bps = gutter.tags, proc.breakpoints or {}
  for i, l in ipairs(gutter.children) do set_gutter_label(l, i, t.mark == i and t.kind or nil, bps[i]) end
end

-- The same in every editor open on the processor: the breakpoints are the processor's, so all its
-- editors show the same ones.
function M.redraw_gutters(proc)
  for index, unit in pairs(storage.open_guis) do
    local player = storage.processors[unit] == proc and game.get_player(index)
    if player then M.redraw_gutter(player) end
  end
end

-- Toggle the breakpoint on a line (a click on its number).
function M.toggle_breakpoint(player, line)
  local proc = open_proc(player)
  if not proc then return end
  proc.breakpoints = proc.breakpoints or {}
  proc.breakpoints[line] = not proc.breakpoints[line] or nil
  M.redraw_gutters(proc)
end

-- What an edit that replaced `removed` with `inserted` after byte `pre` of `old` does to the lines:
-- the first line it moves or deletes, how many lines it deletes there and how many it adds.
local function line_move(old, pre, removed, inserted)
  local r = select(2, removed:gsub("\n", ""))
  local a = select(2, inserted:gsub("\n", ""))
  if r == 0 and a == 0 then return 1, 0, 0 end
  local start = select(2, old:sub(1, pre):gsub("\n", "")) + 1
  -- whole lines added or removed at the start of a line move that line too
  local at_start = pre == 0 or old:byte(pre) == 10
  local function whole(x) return x == "" or x:sub(-1) == "\n" end
  return (at_start and whole(removed) and whole(inserted)) and start or start + 1, r, a
end

-- Keep breakpoints on their lines when `r` lines from line `first` on are replaced with `a` others:
-- lines below move, deleted lines lose theirs. Returns whether any could have moved, and the list of
-- lines that lost theirs (or nil).
local function move_breakpoints(proc, first, r, a)
  local bps = proc.breakpoints
  if not (bps and next(bps)) or r == 0 and a == 0 then return false end
  local moved, lost = {}, nil
  for l in pairs(bps) do
    if l < first then moved[l] = true
    elseif l >= first + r then moved[l + a - r] = true
    else
      lost = lost or {}
      lost[#lost + 1] = l
    end
  end
  if lost then table.sort(lost) end
  proc.breakpoints = moved
  return true, lost
end

-- The same for an edit of the text (see line_move).
function M.shift_breakpoints(proc, old, pre, removed, inserted)
  return move_breakpoints(proc, line_move(old, pre, removed, inserted))
end

-- Mark line `line` (or none) in the gutter: "paused" or "error".
local function mark_line(gutter, line, kind, proc)
  local t = gutter.tags
  if t.mark == line and t.kind == kind then return false end
  local labels = gutter.children
  local bps = proc and proc.breakpoints or {}
  local old = t.mark and labels[t.mark]
  if old then set_gutter_label(old, t.mark, nil, bps[t.mark]) end
  local new = line and labels[line]
  if new then set_gutter_label(new, line, kind, bps[line]) end
  gutter.tags = new and { mark = line, kind = kind } or {}
  return new ~= nil
end

-- The source line a paused program, or one that stopped on an error, is at.
-- nil when the editor text isn't the program that ran (the numbers would be off).
function M.current_line(proc, text)
  if text ~= proc.source then return nil end
  if proc.compile_error then
    local line = tonumber(proc.compile_error:match("^(%d+):"))
    if line then return line, "error" end
    return nil
  end
  local vm = proc.vm
  if not vm then return nil end
  -- (a line of an imported program has no line in the editor: compiler.LINE_BASE)
  local line
  if vm.status == "error" then line = vm.lines[vm.pc]
  elseif vm.paused then line = vm.lines[vm.cur or vm.pc] end
  if line and line >= vm_mod.LINE_BASE then return nil end
  if line then return line, vm.status == "error" and "error" or "paused" end
end

-- Show the current line: mark its number in the gutter and scroll to it, once
-- each time it changes.
function M.show_current_line(player, proc)
  local gutter, code = el_(player, "mp_gutter"), el_(player, "mp_code")
  if not (gutter and code) then return end
  local line, kind = M.current_line(proc, code.text)
  if mark_line(gutter, line, kind, proc) then
    M.scroll_editor_to(player, line)
  end
end

-- Bring a line into view on the next tick, after the layout has caught up.
function M.scroll_editor_to(player, line)
  storage.pending_editor_scroll = storage.pending_editor_scroll or {}
  storage.pending_editor_scroll[player.index] = { at = game.tick + 1, line = line }
end

-- Grey out what does nothing right now: Run while the editor's program is
-- already running, Pause unless it is running, Stop once it is stopped.
-- (Step always does something: pauses, steps, or starts paused.)
function M.refresh_buttons(player, proc)
  local text = M.source_text(player)
  local vm = proc.vm
  local same = text == proc.source and not proc.compile_error
  local running = vm ~= nil and not vm.paused and (vm.status == "running" or vm.status == "waiting")
  local enabled = {
    run = not (same and running),
    pause = running,
    step = true,
    stop = vm ~= nil and not vm.stopped,
    reset = true,
  }
  for k, on in pairs(enabled) do
    local b = el_(player, "mp_" .. k)
    if b and b.enabled ~= on then b.enabled = on end
  end
  M.refresh_undo_buttons(player)
end

-- Grey out Undo and Redo while there is nothing to undo or redo.
function M.refresh_undo_buttons(player)
  local h = undo_history(player)
  for _, k in ipairs({ "undo", "redo" }) do
    local b = el_(player, "mp_" .. k)
    local on = h ~= nil and #h[k] > 0
    if b and b.enabled ~= on then b.enabled = on end
  end
end

-- Returns the state as rich text, and the detail as plain text (or nil): an error
-- message can quote the program's own strings, which mustn't be drawn as rich text.
-- (A frozen processor's state is a localised string.)
local status_text
function M.status_text(proc)
  local text, detail = status_text(proc)
  if not detail and proc.import_error and not proc.compile_error then
    -- a library program it imports was saved with code it doesn't compile with
    text, detail = text .. " [color=yellow](old version of an import)[/color]", proc.import_error
  end
  local vm = proc.vm -- nil: no program yet
  if proc.frozen and vm and not proc.compile_error and not vm.paused and (vm.status == "running" or vm.status == "waiting") then
    text = { "", text, " [color=#80c8ff]", { "macroprocessor.status-frozen" }, "[/color]" }
  end
  return text, detail
end

status_text = function(proc)
  if proc.compile_error then
    return "[color=red]Compile error:[/color]", proc.compile_error
  end
  local vm = proc.vm
  if not vm then return "No program yet. Write some code and press Run." end
  local s = vm.status
  local text
  if vm.paused then
    text = "[color=yellow]Paused[/color]"
    if vm.wait then text = text .. " (waiting for " .. vm_mod.describe_wait(vm.wait, signals.name_of) .. ")" end
    return text, vm.assertion
      and vm.assertion .. " (" .. vm_mod.line_text(vm, vm.lines[vm.cur or vm.pc]) .. ")" or nil
  end
  if vm.step_line and (s == "running" or s == "waiting") then
    text = "[color=yellow]Stepping[/color]"
    if vm.wait then text = text .. " (waiting for " .. vm_mod.describe_wait(vm.wait, signals.name_of) .. ")"
    elseif vm.wake_tick then text = text .. " (waiting until tick " .. tostring(vm.wake_tick) .. ")" end
    return text .. ". It pauses at the next line."
  elseif s == "running" then
    text = "[color=green]Running[/color]"
    if vm.hmain then text = text .. " (in an event handler)" end
  elseif s == "waiting" then
    if vm.idle then
      text = "[color=green]Running[/color] (end of program, waiting for events)"
    elseif vm.wait then
      text = "[color=green]Running[/color] (waiting for " .. vm_mod.describe_wait(vm.wait, signals.name_of) .. ")"
    elseif vm.until_wait then
      text = "[color=green]Running[/color] (in wait_until)"
    else
      text = "[color=green]Running[/color] (waiting until tick " .. tostring(vm.wake_tick) .. ")"
    end
  elseif s == "halted" then
    text = vm.stopped and "Stopped" or "[color=green]Finished[/color]"
  elseif s == "error" then
    return "[color=red]Error:[/color]", tostring(vm.error)
  else
    text = s
  end
  if proc.no_power and not proc.frozen and (s == "running" or s == "waiting") then
    text = text .. " [color=yellow](no power)[/color]"
  end
  return text
end

function M.refresh(player, proc)
  local frame = M.get_frame(player)
  if not frame then return end
  local status, detail = find(frame, "mp_status"), find(frame, "mp_status_detail")
  local text, more = M.status_text(proc)
  if status then status.caption = text end
  if detail then
    detail.caption = more or ""
    detail.visible = more ~= nil
  end
  M.refresh_buttons(player, proc)
  M.refresh_title(player)
  M.fade_note(player)
  M.show_current_line(player, proc)
  local log = find(frame, "mp_log")
  if log then M.render_console(player, log, M.console_lines(proc)) end
  M.render_debug(player, find(frame, "mp_debug"), proc)
  local btn = find(frame, "mp_scroll_end")
  if btn then btn.toggled = M.following(player) end
end

---------------------------------------------------------------------------
-- Debug pane: the live input and output signals, and the program's variables
-- while it is paused (or stopped on an error). Read-only. Redrawn only when
-- what it shows changes; the variables only when the program has moved.
---------------------------------------------------------------------------

local MAX_VALUE = 160 -- characters of a variable's value shown
local DEBUG_LINE_WIDTH = DEBUG_WIDTH - 24 - 8 - 12 -- less the frame's and the pane's padding, and the scroll bar

local function sorted_signals(list)
  table.sort(list, function(a, b) return a[1] < b[1] end)
  return list
end

local function input_list(entity, connector)
  local r = {}
  for _, s in ipairs(entity.get_signals(connector) or {}) do
    r[#r + 1] = { vm_mod.signal_key(s.signal), s.signal, s.count }
  end
  return sorted_signals(r)
end

local function output_list(vm, wire)
  local r = {}
  for key, value in pairs(vm.outputs[wire] or {}) do
    local sig = vm.out_signals[key]
    if sig then r[#r + 1] = { key, sig, value } end
  end
  return sorted_signals(r)
end

local function value_text(v)
  local ok, text = pcall(V.repr, v)
  V.ops = 0
  text = ok and text or "?"
  text = text:gsub("\n", " ")
  if #text > MAX_VALUE then text = text:sub(1, MAX_VALUE) .. "..." end
  return text
end

-- The globals and each open function call (innermost first), as entries of the pane: { "sub", whose variables }
-- and { "row", name, value } each.
local function variable_rows(vm)
  local out = {}
  local function add(names, values)
    local rows = {}
    for slot, name in pairs(names) do
      local v = values[slot]
      -- (a name with a bracket is the compiler's own, see hide_default_names)
      if v ~= nil and not (type(v) == "table" and v.t == "func") and not name:find("(", 1, true) then
        rows[#rows + 1] = { name, v }
      end
    end
    table.sort(rows, function(a, b) return a[1] < b[1] end)
    for _, r in ipairs(rows) do out[#out + 1] = { "row", r[1], value_text(r[2]) } end
    if #rows == 0 then out[#out + 1] = { "line", "(none yet)" } end
  end
  for i = #vm.frames, 1, -1 do
    local f = vm.frames[i]
    local fn = vm.functions[f.fi]
    if fn then
      out[#out + 1] = { "sub", tostring(fn.name) .. "()" }
      add(fn.local_names or {}, f.locals or {})
    end
  end
  if #vm.frames > 0 then out[#out + 1] = { "sub", "Globals" } end
  add(vm.var_names or {}, vm.vars or {})
  return out
end
M.variable_rows = variable_rows

-- 1234567 -> "1,234,567"
local function with_commas(n)
  local s = string.format("%d", n):reverse():gsub("(%d%d%d)", "%1,"):reverse()
  return (s:gsub("^,", ""))
end

-- A wire's signals as slot tiles, like the game's circuit network windows:
-- the wire's colour, the signal's icon, the value in the corner, the name as tooltip.
local SLOT_STYLE = { red = "red_circuit_network_content_slot", green = "green_circuit_network_content_slot" }
local SPRITE_TYPE = { virtual = "virtual-signal" }

local function tile_specs(wire, list)
  local r = {}
  for _, s in ipairs(list) do
    local key, sig, value = s[1], s[2], s[3]
    local path = (SPRITE_TYPE[sig.type] or sig.type or "item") .. "/" .. sig.name
    if not helpers.is_valid_sprite_path(path) then path = "utility/questionmark" end
    r[#r + 1] = { wire = wire, sprite = path, number = value,
      tip = signals.name_of(key, sig) .. " = " .. string.format("%d", value) }
  end
  return r
end

function M.render_debug(player, pane, proc)
  if not pane then return end
  local vm, entity = proc.vm, proc.entity
  -- what to show: { "h", heading } | { "tiles", specs } | { "line", text } | { "sub", smaller heading }
  -- | { "row", name, value, tooltip } | { "time", name, value, tooltip }: the script time
  local out = {}
  local function tiles(heading, red, green)
    out[#out + 1] = { "h", heading }
    -- one block of tiles per wire, red above green
    if #red > 0 then out[#out + 1] = { "tiles", tile_specs("red", red) } end
    if #green > 0 then out[#out + 1] = { "tiles", tile_specs("green", green) } end
    if #red + #green == 0 then out[#out + 1] = { "line", "(nothing)" } end
  end
  if entity and entity.valid then
    tiles("Inputs", input_list(entity, defines.wire_connector_id.combinator_input_red),
      input_list(entity, defines.wire_connector_id.combinator_input_green))
  end
  tiles("Outputs", vm and output_list(vm, "red") or {}, vm and output_list(vm, "green") or {})
  local t = pane.tags or {}
  if vm and (vm.paused or vm.status == "error") then
    -- the variables only change while the program runs: work them out once per stop
    local vkey = tostring(vm.paused_at) .. ":" .. tostring(vm.cur) .. ":" .. vm.status .. ":" .. tostring(vm.pc)
    if t.vkey ~= vkey or not t.vrows then
      t.vkey, t.vrows = vkey, variable_rows(vm)
    end
    out[#out + 1] = { "h", "Variables" }
    for _, r in ipairs(t.vrows) do out[#out + 1] = r end
  else
    t.vkey, t.vrows = nil, nil
  end
  -- what this processor costs, averaged over the last second (measured while the editor is open)
  out[#out + 1] = { "h", "Cost" }
  local steps, time, measured = cost.readout(entity and entity.valid and entity.unit_number or 0)
  if steps then
    local budget = settings.global["macroprocessor-instructions-per-tick"].value
    out[#out + 1] = { "row", "Steps", string.format("%.1f of %s", steps, with_commas(budget)),
      "Program steps per tick, averaged over the last second, and the most it can run (a map setting)." }
    -- Lua can't read the time, only show it as "Duration: 0.004067ms". So the game translates that for the player,
    -- and M.time_translated takes the number out of it, a tick later.
    if t.measured ~= measured then t.measured, t.time_id = measured, player.request_translation(time) end
    out[#out + 1] = { "time", "Time", t.time or "...", "Script time per tick, averaged over the last second. Measured "
      .. "on this computer, so it differs between players. F4 > show-time-usage shows the whole mod's time." }
  else
    out[#out + 1] = { "line", "measuring..." }
  end
  if vm and vm.mem then -- last counted at a memory check (script/vm.lua)
    local most = vm_mod.MAX_MEMORY
    local percent = math.floor(math.min(vm.mem, most) / most * 100) -- (rounded down: 100% is really full)
    local items = vm.mem > most and "More than " .. with_commas(most) or with_commas(vm.mem) .. " of " .. with_commas(most)
    out[#out + 1] = { "row", "Memory", percent < 1 and "< 1%" or percent .. "%", items .. " items. List values, dict "
      .. "entries and long texts count as items. The program stops with an error when it holds more than that." }
  end
  -- whose My programs its plain imports come from (control.lua, proc.import_owner)
  out[#out + 1] = { "h", "Owner" }
  local owner = proc.import_owner and game.get_player(proc.import_owner)
  out[#out + 1] = { "line", owner and owner.name or "(none yet)" }
  -- redraw only when something changed
  local parts = {}
  for _, e in ipairs(out) do
    if e[1] == "tiles" then
      for _, s in ipairs(e[2]) do parts[#parts + 1] = s.wire .. s.sprite .. s.number end
    else
      parts[#parts + 1] = e[1] .. e[2] .. "\0" .. (e[1] ~= "time" and e[3] or "") .. "\0" .. (e[1] == "row" and e[4] or "")
    end
  end
  local key = table.concat(parts, "\n")
  if t.key == key then
    pane.tags = t
    return
  end
  t.key = key
  pane.clear()
  local first, name_width = true, nil
  for i, e in ipairs(out) do
    if e[1] == "row" or e[1] == "time" then
      if not name_width then
        -- both columns get a width, the same in all rows under one heading: a long name is cut short, and a
        -- long value wraps
        local longest = 0
        for k = i, #out do
          if out[k][1] == "h" then break end
          if out[k][1] == "row" or out[k][1] == "time" then longest = math.max(longest, #out[k][2]) end
        end
        name_width = math.min(96, math.max(56, 9 * longest))
      end
      local row = pane.add({ type = "flow", name = e[1] == "time" and "mp_cost" or nil, direction = "horizontal" })
      row.style.horizontal_spacing = 8
      local name = row.add({ type = "label", caption = e[2], style = "macroprocessor_debug_name", tooltip = e[4] or e[2] })
      name.style.width = name_width
      local value = row.add({ type = "label", name = e[1] == "time" and "mp_cost_time" or nil, caption = e[3],
        style = "macroprocessor_debug_line", tooltip = e[4] })
      value.style.width = DEBUG_LINE_WIDTH - 8 - name_width
    end
    if e[1] == "h" then
      local h = pane.add({ type = "label", caption = e[2], style = "macroprocessor_log_heading" })
      if not first then h.style.top_margin = 12 end -- space between sections
      h.style.bottom_margin = 2
      first, name_width = false, nil
    elseif e[1] == "line" then
      pane.add({ type = "label", caption = e[2], style = "macroprocessor_debug_line" })
    elseif e[1] == "sub" then
      local h = pane.add({ type = "label", caption = e[2], style = "macroprocessor_debug_sub" })
      if out[i - 1][1] ~= "h" then h.style.top_margin = 6 end
    elseif e[1] == "tiles" then
      local grid = pane.add({ type = "table", column_count = 5 })
      grid.style.horizontal_spacing = 0
      grid.style.vertical_spacing = 0
      grid.style.bottom_margin = 6 -- space between the red and the green wire's tiles
      for _, s in ipairs(e[2]) do
        grid.add({ type = "sprite-button", style = SLOT_STYLE[s.wire], sprite = s.sprite, number = s.number,
          tooltip = s.tip })
      end
    end
  end
  pane.tags = t
end

-- on_string_translated: the script time that render_debug asked for. text: "Duration: 0.004067ms", in the player's
-- language. Without redrawing the pane, because it changes every second.
function M.time_translated(player, id, text)
  local pane = el_(player, "mp_debug")
  local t = pane and pane.tags
  if not (t and t.time_id == id) then return end
  local whole, part = text:match("(%d+)[.,](%d+)")
  t.time = whole and string.format("%.4f ms", tonumber(whole .. "." .. part)) or text
  pane.tags = t
  local row = pane.mp_cost
  if row then row.mp_cost_time.caption = t.time end
end

-- Shows the log in the console's text box. The box is sized to its text, so setting the text
-- doesn't move the pane's scroll position. Selected text is lost when new lines arrive.
-- While following, it scrolls to the end only when there is something new, so a player who has
-- scrolled up stays there until then.
local LOG_INNER_W, LOG_INNER_H = VIEW_W - 8 - SCROLLBAR, VIEW_H - 8 - SCROLLBAR -- macroprocessor_log_pane
function M.render_console(player, pane, lines)
  local box = pane.mp_log_text
  if not (box and box.valid) then return end
  local seq, clears, edits = lines.seq or 0, lines.clears or 0, lines.edits or 0
  local t = box.tags or {}
  local mode = M.time_mode(player)
  if t.seq == seq and t.clears == clears and t.n == #lines and (t.edits or 0) == edits
    and t.time == mode then return end
  local out, longest, height = {}, 0, 0
  for i = 1, #lines do
    local text = vm_mod.show_line(lines[i], mode)
    if text:sub(1, 1) == "\1" then text = text:sub(2) end -- help() heading
    out[i] = text
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do -- print("a\nb") is one line of the log, but two here
      height = height + 1
      if #line > longest then longest = #line end
    end
  end
  local text = table.concat(out, "\n")
  -- New: lines were added (seq also counts when the log is full and old lines drop off), the console
  -- was cleared, or print(end="") added text to the last line. Not new: the same lines with other
  -- time stamps. They are as tall as before, so the view stays where it is.
  local new = t.seq ~= seq or t.clears ~= clears or ((t.edits or 0) ~= edits and box.text ~= text)
  box.text = text
  box.style.width = math.max(LOG_INNER_W, math.ceil(longest * CHAR_WIDTH) + PAD_H)
  box.style.height = math.max(LOG_INNER_H, height * LINE_HEIGHT + PAD_V)
  box.tags = { seq = seq, clears = clears, n = #lines, edits = edits, time = mode }
  if new and M.following(player) then M.request_scroll(player) end
end

-- How this player's console shows time stamps (the console-time setting).
function M.time_mode(player)
  local s = player.mod_settings and player.mod_settings["macroprocessor-console-time"]
  return s and s.value or "game-time"
end

-- Following = scroll to the end when something new is printed. On when the editor
-- opens; the follow button toggles it. (Factorio can't report scrolling, so the
-- mod can't switch it off by itself when you scroll up.)
function M.following(player)
  return storage.console_follow and storage.console_follow[player.index] or false
end

function M.set_following(player, on)
  storage.console_follow = storage.console_follow or {}
  storage.console_follow[player.index] = on or nil
  local frame = M.get_frame(player)
  local btn = frame and find(frame, "mp_scroll_end")
  if btn then btn.toggled = on and true or false end
  if on then M.request_scroll(player) else M.drop_scroll(player) end
end

-- Scroll the console to the end. scroll_to_bottom() right after the text changes uses the
-- old layout and lands short, so it runs on the next tick (see run_pending_scrolls). The new
-- lines may not be laid out by then either, so it runs once more SCROLL_AGAIN ticks later.
-- A new request never delays a scroll that is already waiting, only the second one.
-- pending_scroll holds the tick of the first scroll and pending_scroll_again of the second.
-- Saves from 1.3.2 and older only have pending_scroll.
local SCROLL_AGAIN = 5
function M.request_scroll(player)
  local i, at = player.index, game.tick + 1
  storage.pending_scroll = storage.pending_scroll or {}
  storage.pending_scroll[i] = math.min(storage.pending_scroll[i] or at, at)
  storage.pending_scroll_again = storage.pending_scroll_again or {}
  storage.pending_scroll_again[i] = at + SCROLL_AGAIN
end

function M.drop_scroll(player)
  if storage.pending_scroll then storage.pending_scroll[player.index] = nil end
  if storage.pending_scroll_again then storage.pending_scroll_again[player.index] = nil end
end

local function scroll_consoles(pending, tick)
  for index, at in pairs(pending or {}) do
    if tick >= at then
      pending[index] = nil
      local player = game.get_player(index)
      local frame = player and M.get_frame(player)
      local log = frame and find(frame, "mp_log")
      if log then log.scroll_to_bottom() end
    end
  end
end

function M.run_pending_scrolls(tick)
  local ed = storage.pending_editor_scroll
  if ed and next(ed) then
    for index, p in pairs(ed) do
      if tick >= p.at then
        ed[index] = nil
        local player = game.get_player(index)
        local gutter = player and el_(player, "mp_gutter")
        local label = gutter and gutter.children[p.line]
        local pane = label and el_(player, "mp_editor")
        if pane then pane.scroll_to_element(label, "in-view") end
      end
    end
  end
  scroll_consoles(storage.pending_scroll, tick)
  scroll_consoles(storage.pending_scroll_again, tick)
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
-- Editor helpers: auto-indent on Enter, tabs -> spaces, smart backspace, by
-- the player's indent width (setting macroprocessor-indent-width, default 4).
-- Factorio has no caret API beyond select(), so we diff against the previous
-- text to find where the edit happened.
---------------------------------------------------------------------------

M.DEFAULT_INDENT = 4

-- Returns new_text, caret (characters before the caret) or nil if no change.
-- width: spaces per indentation level (default 4).
function M.edit_assist(old, new, width)
  width = width or M.DEFAULT_INDENT
  local INDENT = string.rep(" ", width)
  local pre, removed, inserted = text_util.diff(old, new)

  if inserted:find("\t", 1, true) then
    local fixed = inserted:gsub("\t", INDENT)
    return new:sub(1, pre) .. fixed .. new:sub(pre + #inserted + 1), pre + #fixed
  end

  if inserted == "\n" and removed == "" then
    -- Enter in a run of newlines is ambiguous; assume it was pressed at the end of the earlier line.
    while pre > 0 and new:byte(pre) == 10 do pre = pre - 1 end
    local line_start = pre
    while line_start > 0 and new:byte(line_start) ~= 10 do line_start = line_start - 1 end
    local prev_line = new:sub(line_start + 1, pre)
    local indent = prev_line:match("^ *")
    local code = text_util.rtrim((prev_line:gsub("#.*$", "")))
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
      local target = math.floor(#before / width) * width
      if target < #before then
        return new:sub(1, line_start + target) .. new:sub(pre + 1), line_start + target
      end
    end
  end
  return nil
end

local function all_breakpoints(proc)
  local list = {}
  for l in pairs(proc.breakpoints or {}) do list[#list + 1] = l end
  table.sort(list)
  return list
end

local function set_breakpoints(proc, list)
  proc.breakpoints = nil
  for _, l in ipairs(list or {}) do
    proc.breakpoints = proc.breakpoints or {}
    proc.breakpoints[l] = true
  end
end

-- Undo histories: storage.editor_undo[player_index] = { key = the program in the editor, all = { [key] =
-- history } }. Every program has its own, so Undo never goes to another program. The history of a
-- program that isn't in the editor also has the breakpoints it had there (points).
local function undo_key(name, shared)
  if not name then return "" end -- code that belongs to no library program
  return (shared == true and "s:" or shared and "m:" .. shared .. ":" or "p:") .. name
end

local function undo_set(player)
  storage.editor_undo = storage.editor_undo or {}
  local set = storage.editor_undo[player.index]
  if not set then
    set = { key = undo_key(M.library_current(player)), all = {} }
    storage.editor_undo[player.index] = set
  end
  return set
end

function undo_history(player)
  local set = storage.editor_undo and storage.editor_undo[player.index]
  return set and set.all[set.key]
end

-- Remember an edit for Undo. fields (see script/undo.lua), what the editor keeps in a step:
--   lost     list of the lines that lost their breakpoint when the text last changed over this step,
--            numbered as before that. They get it back when it changes back.
--   lines    { first, removed, added }: how the edit moved the lines (see line_move), when auto-indent
--            changed the text too, so that old and new don't show it
--   whole    true when another program replaced the text: it lost all its breakpoints
--   replaced true when the mod put the text there, not the player
function record_undo(player, old, new, fields)
  local set = undo_set(player)
  local h = set.all[set.key] or undo.new()
  set.all[set.key] = h
  undo.record(h, old, new, game.tick, fields)
  undo.limit(set.all, set.key)
  M.refresh_undo_buttons(player)
end

function M.on_text_changed(player, element)
  note_typed(player)
  storage.editor_prev = storage.editor_prev or {}
  local old = storage.editor_prev[player.index] or ""
  local new = element.text
  if #new > compiler.MAX_SOURCE then
    -- a program can't be longer than this, and every edit below scans the whole text
    new = new:sub(1, compiler.MAX_SOURCE)
    element.text = new
    M.library_message(player, { "macroprocessor.editor-too-long", compiler.MAX_SOURCE })
  end
  local text, caret
  local assist = player.mod_settings["macroprocessor-editor-assist"]
  if not assist or assist.value then
    local w = player.mod_settings["macroprocessor-indent-width"]
    text, caret = M.edit_assist(old, new, w and w.value or M.DEFAULT_INDENT)
  end
  local pre, removed, inserted = text_util.diff(old, new)
  if text then
    element.text = text
    element.select(caret + 1, caret)
  else
    caret = pre + #inserted -- the caret is after what was typed
  end
  storage.editor_prev[player.index] = element.text
  local proc = open_proc(player)
  local first, r, a = line_move(old, pre, removed, inserted)
  local moved, lost
  if proc then moved, lost = move_breakpoints(proc, first, r, a) end
  local lines = text and r + a > 0 and { first, r, a } or nil
  record_undo(player, old, element.text, { lost = lost, lines = lines })
  local gutter = el_(player, "mp_gutter")
  if gutter then
    M.fit_code(element, gutter, proc)
    if moved then M.redraw_gutters(proc) end
    M.scroll_editor_to(player, select(2, element.text:sub(1, caret):gsub("\n", "")) + 1)
  end
  M.refresh_title(player)
end

---------------------------------------------------------------------------
-- Program library sidebar (like an editor's file list)
--
--                 [+] [copy] [rename] [delete] [share]   (My programs: no title)
--   [ name field, shown for Save (a new program) / Rename ]
--   list of the player's own programs; click one to load it. Right-aligned in each row: how many
--   processors run it (script/usage.lua)
--   Shared library                    [copy] [delete]
--   list of the force's shared programs, the same
--   Library mods                              [copy]
--   list of the programs of all library mods, by the name that imports them (std.network), the same.
--   They can't be changed. Only there when a library mod is (script/packs.lua)
--   My blueprints                       [book] [copy]
--   list of the programs in the player's blueprint library (script/blueprints.lua), hidden while there
--   are none; click one to copy it. Right-aligned: what My programs has of it (new, same,
--   newer, older, differs)
--
-- Save and Save and deploy are in the Program header, with the message line.
-- The loaded program is highlighted in one of the lists.
--
-- State in element tags: mp_lib_list.tags = { current = name loaded/saved
-- last, current_shared = true if it is in the Shared library, or the prefix of its library mod },
-- mp_lib_name.tags = { mode =
-- "new" | "rename", armed = name to overwrite, deploy = Save and deploy asked
-- for the name }, mp_lib_delete.tags and mp_lib_shared_delete.tags = { armed =
-- name }, mp_lib_shared_copy.tags and mp_book_list.tags = { armed = what a second click replaces,
-- or "[book]" for a book without the blueprints that aren't there yet }. mp_book_list.tags.rows = what it shows.
---------------------------------------------------------------------------

-- Small icon button in the style of the window's close button. If the sprite
-- can't be used for any reason, falls back to a short text button instead of
-- breaking the editor.
local FALLBACK = { add = "+", rename = "Ren", delete = "Del", share = "Shr", follow = "End", clear = "Clr", copy = "Cpy", book = "Book" }
function icon_button(parent, name, kind, action, tooltip)
  -- (LuaGuiElement methods are bound: parent.add takes only the spec, so wrap it in a closure)
  local ok, b = pcall(function()
    return parent.add({ type = "sprite-button", name = name, sprite = "macroprocessor-tool-" .. kind,
      style = "frame_action_button", tags = { mp_action = action }, tooltip = tooltip })
  end)
  if ok then return b end
  log("macroprocessor: icon button " .. kind .. " fell back to text: " .. tostring(b))
  b = parent.add({ type = "button", name = name, caption = FALLBACK[kind], tags = { mp_action = action },
    tooltip = tooltip })
  b.style.minimal_width = 0
  b.style.height = 24
  return b
end

-- Section header: caption (if any), then buttons on the right. The row is as wide
-- as the sidebar's inside: the caption is cut short before a button ("Delete?",
-- wider than the icon it replaces) can be pushed out of it.
local function section_head(side, caption, tooltip)
  local head = side.add({ type = "flow", direction = "horizontal" })
  head.style.vertical_align = "center"
  head.style.horizontal_spacing = 2
  head.style.width = SIDEBAR_WIDTH - 24
  if caption then
    local label = head.add({ type = "label", caption = caption, style = "caption_label", tooltip = tooltip })
    label.style.minimal_width = 0
    label.style.horizontally_squashable = true
  end
  local gap = head.add({ type = "empty-widget" })
  gap.style.horizontally_stretchable = true
  return head
end

-- Delete icon, and the red "Delete?" button it turns into on the first click.
local function delete_buttons(head, name, action, tooltip)
  icon_button(head, name, "delete", action, tooltip)
  local sure = head.add({ type = "button", name = name .. "_sure", style = "red_button",
    caption = { "macroprocessor.lib-delete-confirm" }, tags = { mp_action = action },
    tooltip = { "macroprocessor.lib-delete-confirm-tooltip" } })
  sure.style.minimal_width = 0
  sure.style.height = 24
  sure.style.padding = { 0, 6 }
  sure.visible = false
end

-- Looks like a list-box. Its rows are filled in by fill_list.
local function lib_list(side, name, tooltip)
  local list = side.add({ type = "scroll-pane", name = name, style = "list_box_scroll_pane", tooltip = tooltip,
    horizontal_scroll_policy = "never", vertical_scroll_policy = "auto" })
  list.style.top_margin = 4
  list.style.horizontally_stretchable = true
  list.style.vertically_stretchable = true
  list.style.minimal_height = 100
  return list
end

function M.build_sidebar(body, player)
  local side = body.add({ type = "frame", name = "mp_lib_side", style = "inside_shallow_frame_with_padding",
    direction = "vertical" })
  side.style.width = SIDEBAR_WIDTH
  side.style.vertically_stretchable = true
  -- My programs: no title, so its five buttons (one of them "Delete?") have the row
  local head = section_head(side)
  icon_button(head, "mp_lib_new", "add", "lib_new", { "macroprocessor.lib-new-tooltip" })
  icon_button(head, "mp_lib_save_copy", "copy", "lib_save_copy", { "macroprocessor.lib-save-copy-tooltip" })
  icon_button(head, "mp_lib_rename", "rename", "lib_rename", { "macroprocessor.lib-rename-tooltip" })
  delete_buttons(head, "mp_lib_delete", "lib_delete", { "macroprocessor.lib-delete-tooltip" })
  icon_button(head, "mp_lib_share", "share", "lib_share", { "macroprocessor.lib-share-tooltip" })

  local name = side.add({ type = "textfield", name = "mp_lib_name", lose_focus_on_confirm = true,
    tooltip = { "macroprocessor.lib-name-tooltip" } })
  name.style.horizontally_stretchable = true
  name.style.maximal_width = SIDEBAR_WIDTH - 24
  name.style.top_margin = 4
  name.visible = false

  lib_list(side, "mp_lib_list", { "macroprocessor.library-tooltip" })

  local shead = section_head(side, { "macroprocessor.shared-heading" }, { "macroprocessor.shared-tooltip" })
  shead.style.top_margin = 8
  icon_button(shead, "mp_lib_shared_copy", "copy", "lib_copy_shared", { "macroprocessor.lib-copy-shared-tooltip" })
  delete_buttons(shead, "mp_lib_shared_delete", "lib_delete_shared", { "macroprocessor.lib-shared-delete-tooltip" })
  lib_list(side, "mp_lib_shared_list")

  -- one section for all library mods, however many there are
  if packs.prefixes()[1] then
    local tooltip = { "macroprocessor.pack-tooltip" }
    for _, prefix in ipairs(packs.prefixes()) do
      local pack = packs.all()[prefix]
      tooltip = { "", tooltip, "\n\n", { "macroprocessor.pack-tooltip-mod", pack.title, prefix, pack.tooltip } }
    end
    local phead = section_head(side, { "macroprocessor.pack-heading" }, tooltip)
    phead.style.top_margin = 8
    icon_button(phead, "mp_lib_pack_copy", "copy", "lib_copy_pack", { "macroprocessor.lib-copy-pack-tooltip" })
    lib_list(side, "mp_lib_pack_list")
  end

  local bhead = section_head(side, { "macroprocessor.book-heading" }, { "macroprocessor.book-tooltip" })
  bhead.style.top_margin = 8
  icon_button(bhead, "mp_book_save", "book", "book_save", { "macroprocessor.book-save-tooltip" })
  icon_button(bhead, "mp_book_copy", "copy", "book_copy_all", { "macroprocessor.book-copy-all-tooltip" })
  lib_list(side, "mp_book_list")
end

local function el(player, name)
  local frame = M.get_frame(player)
  return frame and find(frame, name)
end
el_ = el

local function set_tag(e, key, value)
  local t = e.tags
  t[key] = value
  e.tags = t
end

local shelf_of = library.shelf_of

-- The lists of programs that can be loaded: { element, the shelves in it (see library.shelf_of) } each.
local function lists(player)
  local out = { { el(player, "mp_lib_list"), { false } }, { el(player, "mp_lib_shared_list"), { true } } }
  if not (out[1][1] and out[2][1]) then return nil end
  local list = el(player, "mp_lib_pack_list")
  if list then out[#out + 1] = { list, packs.prefixes() } end
  return out
end

local function delete_button(shared) return shared and "mp_lib_shared_delete" or "mp_lib_delete" end

-- Forget pending second clicks (any other action cancels them).
function M.disarm_library(player)
  for _, b in ipairs({ "mp_lib_delete", "mp_lib_shared_delete" }) do
    local del, sure = el(player, b), el(player, b .. "_sure")
    if del then set_tag(del, "armed", nil); del.visible = true end
    if sure then sure.visible = false end
  end
  for _, n in ipairs({ "mp_lib_name", "mp_lib_shared_copy", "mp_lib_pack_copy", "mp_book_list" }) do
    local e = el(player, n)
    if e then set_tag(e, "armed", nil) end
  end
  M.clear_note(player, true)
end

-- Copying over a different program of the player needs a second click. what: a name, or M.COPY_ALL.
-- shared: from the Shared library or a library mod (its prefix), else from My blueprints.
M.COPY_ALL = "[all]" -- (no program can have this name)
local function copy_tags(player, shared)
  if type(shared) == "string" then return el(player, "mp_lib_pack_copy") end
  return el(player, shared and "mp_lib_shared_copy" or "mp_book_list")
end
function M.copy_armed(player, shared)
  local e = copy_tags(player, shared)
  return e and e.tags.armed
end
function M.arm_copy(player, shared, what)
  M.disarm_library(player)
  local e = copy_tags(player, shared)
  if e then set_tag(e, "armed", what) end
end

-- Notes in the Program header. A plain note fades out after NOTE_TICKS; a
-- sticky one (a prompt, or a question waiting for a second click) stays until
-- the next library action.
local NOTE_TICKS, NOTE_FADE = 300, 60
local NOTE_COLOR = { 255, 230, 192 }

function M.library_message(player, text, sticky)
  local f = save_frame(player)
  if f then -- the question is in front of the note
    local problem = f.mp_ask_body.mp_ask_problem
    problem.caption, problem.visible = text or "", text ~= nil
  end
  local note = el(player, "mp_note")
  if not note then return end
  local locked = el(player, "mp_read_only")
  if locked then locked.visible = false end -- (they share the place, and the note goes first)
  note.caption = text or ""
  note.tooltip = text or "" -- the whole note when it is cut short
  note.style.font_color = NOTE_COLOR
  note.tags = { ends = not sticky and game.tick + NOTE_TICKS or nil, sticky = sticky or nil }
end

-- Clear the note (only a sticky one if sticky_only).
function M.clear_note(player, sticky_only)
  local note = el(player, "mp_note")
  if not note or (sticky_only and not note.tags.sticky) then return end
  note.caption = ""
  note.tooltip = ""
  note.tags = {}
end

function M.fade_note(player)
  local note = el(player, "mp_note")
  local ends = note and note.tags.ends
  if not ends then return end
  local left = ends - game.tick
  if left <= 0 then return M.clear_note(player) end
  if left < NOTE_FADE then
    local a = left / NOTE_FADE
    note.style.font_color = { NOTE_COLOR[1] / 255 * a, NOTE_COLOR[2] / 255 * a, NOTE_COLOR[3] / 255 * a, a }
  end
end

-- The program this editor has loaded / saved last: name, shared (true if it
-- is in the Shared library, the prefix of a library mod if it is one of its programs).
function M.library_current(player)
  local list = el(player, "mp_lib_list")
  if not list then return nil, false end
  return list.tags.current, list.tags.current_shared or false
end

-- The rows of a Library list: { button, number } each.
local function fill_list(player, list, shelves)
  list.clear()
  for _, shared in ipairs(shelves) do
    for _, name in ipairs(library.names(shelf_of(player, shared))) do
      local row = list.add({ type = "flow", direction = "horizontal" })
      row.style.horizontal_spacing = 0
      row.style.horizontally_stretchable = true
      row.add({ type = "button", caption = type(shared) == "string" and shared .. "." .. name or name,
        style = "macroprocessor_library_item", tags = { mp_action = "lib_load", name = name, shared = shared } })
      row.add({ type = "label", style = "macroprocessor_library_count", ignored_by_interaction = true })
    end
  end
end

-- Highlight the row of `name` of that shelf (nil: none). The number is black on the highlight, like the name.
local COUNT_COLOR, COUNT_COLOR_ON = { 170, 170, 170 }, { 0, 0, 0 }
local function highlight(list, name, shared)
  for _, row in ipairs(list.children) do
    local cells = row.children
    local on = cells[1].tags.name == name and cells[1].tags.shared == shared
    cells[1].toggled = on
    cells[2].style.font_color = on and COUNT_COLOR_ON or COUNT_COLOR
  end
end

-- Show how many processors run each program now.
function M.refresh_counts(player)
  local all = lists(player)
  if not all then return end
  local own, shared, by_pack = usage.count(storage.processors, player.index, player.force.index)
  for _, l in ipairs(all) do
    for _, row in ipairs(l[1].children) do
      local cells = row.children
      local name, from = cells[1].tags.name, cells[1].tags.shared
      local counts = by_pack[from] or from and shared or own
      local n = counts[name] or 0
      local text = tostring(n)
      if cells[2].caption ~= text then
        cells[2].caption = text
        cells[1].style.right_padding = 12 + 8 * #text -- a long name is cut short before the number
        cells[1].tooltip = { "macroprocessor.lib-row-tooltip", cells[1].caption, n }
      end
    end
  end
end

-- The programs in My blueprints, and what the player's own list has of each: { its word, tooltip }.
local STATE_TEXT = {
  new = { "macroprocessor.book-state-new", "macroprocessor.book-row-tooltip-new" },
  same = { "macroprocessor.book-state-same", "macroprocessor.book-row-tooltip-same" },
  newer = { "macroprocessor.book-state-newer", "macroprocessor.book-row-tooltip-newer" },
  older = { "macroprocessor.book-state-older", "macroprocessor.book-row-tooltip-older" },
  differs = { "macroprocessor.book-state-differs", "macroprocessor.book-row-tooltip-differs" },
}
function M.refresh_blueprints(player)
  local list, copy = el(player, "mp_book_list"), el(player, "mp_book_copy")
  if not (list and copy) then return end
  local names, rows = blueprints.names(player), {}
  for i, name in ipairs(names) do rows[i] = name .. "=" .. blueprints.state(player, name) end
  local shown = table.concat(rows, "\n")
  if list.tags.rows == shown then return end -- (new rows would lose a click and the scroll position)
  set_tag(list, "rows", shown)
  list.clear()
  list.visible, copy.visible = names[1] ~= nil, names[1] ~= nil
  for _, name in ipairs(names) do
    local text = STATE_TEXT[blueprints.state(player, name)]
    local row = list.add({ type = "flow", direction = "horizontal" })
    row.style.horizontal_spacing = 0
    row.style.horizontally_stretchable = true
    local b = row.add({ type = "button", caption = name, style = "macroprocessor_library_item",
      tooltip = { text[2], name }, tags = { mp_action = "book_copy", name = name } })
    b.style.right_padding = 64 -- (a long name is cut short before the state)
    local l = row.add({ type = "label", style = "macroprocessor_library_state", ignored_by_interaction = true,
      caption = { text[1] } })
    l.style.font_color = COUNT_COLOR
  end
end

-- The text in the editor now belongs to another program (it was saved under a new name, renamed, shared or
-- deleted), so its history goes there too.
local function move_history(player, name, shared)
  local set, key = storage.editor_undo and storage.editor_undo[player.index], undo_key(name, shared)
  if not set or set.key == key then return end
  local all, h = set.all, set.all[set.key] or undo.new()
  local proc = open_proc(player)
  local points = proc and all_breakpoints(proc)
  local old, old_shared = M.library_current(player)
  all[set.key] = nil
  if old and undo_key(old, old_shared) == set.key and library.get(shelf_of(player, old_shared), old) then
    local left = undo.copy(h) -- the old program is still there, and keeps its history
    left.text, left.points, left.used, left.open = M.source_text(player), points, game.tick, nil
    all[set.key] = left
  end
  local there = key == "" and all[key]
  if there then -- the player's other code without a name comes before it
    undo.append(there, h, M.source_text(player), game.tick, { replaced = true, whole = true, lost = there.points })
    there.points = nil
  else
    all[key] = h
  end
  set.key = key
  undo.limit(all, key)
end

function M.set_library_current(player, name, shared)
  local all = lists(player)
  if not all then return end
  shared = name ~= nil and shared or nil
  move_history(player, name, shared)
  set_tag(all[1][1], "current", name)
  set_tag(all[1][1], "current_shared", shared)
  for _, l in ipairs(all) do highlight(l[1], name, shared or false) end
  M.refresh_title(player)
end

-- The code of a library mod can only be read, as long as it is the mod's own: a processor can also have
-- a changed or an older one, and that one stays editable.
local function lock_code(player, locked)
  local code, label, note = el(player, "mp_code"), el(player, "mp_read_only"), el(player, "mp_note")
  if not (code and label and note) then return end
  if (code.read_only or false) ~= locked then code.read_only = locked end
  local show = locked and note.caption == ""
  if label.visible ~= show then label.visible = show end
  for _, name in ipairs({ "mp_lib_save", "mp_lib_deploy" }) do
    local b = el(player, name)
    if b and b.enabled == locked then b.enabled = not locked end
  end
end

-- "Program: name", with "(shared)" for a shared one, "(std)" for one of the library mod std, and a dot
-- when the editor text differs from the saved copy.
function M.refresh_title(player)
  local title, list = el(player, "mp_prog_title"), el(player, "mp_lib_list")
  if not (title and list) then return end
  local name, shared = list.tags.current, list.tags.current_shared
  local caption = { "macroprocessor.program-untitled" }
  local entry = name and library.get(shelf_of(player, shared), name)
  lock_code(player, entry ~= nil and type(shared) == "string" and entry.source == M.source_text(player))
  if name then
    local unsaved = entry and entry.source ~= M.source_text(player)
    local shown = shared == true and { "", name, " ", { "macroprocessor.shared-tag" } }
      or shared and name .. " (" .. shared .. ")" or name
    caption = { unsaved and "macroprocessor.program-named-unsaved" or "macroprocessor.program-named", shown }
    -- the whole title (it is cut short when the header is full)
    title.tooltip = unsaved and { "", caption, "\n", { "macroprocessor.program-unsaved-tooltip" } } or caption
  else
    title.tooltip = ""
  end
  local key = caption[1] .. "\0" .. (shared == true and "s:" or shared and "m:" .. shared .. ":" or "p:") .. (name or "")
  if title.tags.key ~= key then
    title.caption = caption
    title.tags = { key = key }
  end
end

-- Refill the lists (after the player, or anyone on the force for the shared
-- one, changed them).
function M.refresh_library(player)
  local all = lists(player)
  if not all then return end
  for _, l in ipairs(all) do fill_list(player, l[1], l[2]) end
  M.refresh_counts(player)
  M.refresh_blueprints(player)
  local current, shared = M.library_current(player)
  if current and not library.get(shelf_of(player, shared), current) then current = nil end
  M.set_library_current(player, current, shared)
  M.disarm_library(player)
end

function M.library_delete_armed(player, shared)
  local b = el(player, delete_button(shared))
  return b and b.tags.armed
end

function M.arm_library_delete(player, name, shared)
  M.disarm_library(player)
  local b = el(player, delete_button(shared))
  if b then set_tag(b, "armed", name); b.visible = false end
  local sure = el(player, delete_button(shared) .. "_sure")
  if sure then sure.visible = true end
end

-- Name field for Save (a new program) / Rename: mode, text; nil mode hides it. deploy: the
-- name is for Save and deploy.
function M.show_library_name(player, mode, text, deploy)
  local f = el(player, "mp_lib_name")
  if not f then return end
  f.visible = mode ~= nil
  f.tags = { mode = mode, deploy = deploy or nil }
  f.text = text or ""
  if not mode then M.clear_note(player, true) end
  if mode then
    f.focus()
    f.select_all()
  end
end

-- mode, text, armed (name to overwrite), deploy
function M.library_name_field(player)
  local f = el(player, "mp_lib_name")
  if not (f and f.visible) then return nil end
  return f.tags.mode, f.text, f.tags.armed, f.tags.deploy
end

function M.arm_library_name(player, name)

  local f = el(player, "mp_lib_name")
  if f then set_tag(f, "armed", name) end
end

-- Show this text in the editor, with its line numbers and title.
local function put_text(player, code, text, proc)
  code.text = text
  storage.editor_prev = storage.editor_prev or {}
  storage.editor_prev[player.index] = text
  local gutter = el(player, "mp_gutter")
  if gutter then
    M.fit_code(code, gutter, proc)
    if proc then M.redraw_gutters(proc) end
  end
  M.refresh_title(player)
end

-- New text for the program in the editor. keep_breakpoints: the breakpoints already belong to this text (another player ran it).
function M.set_source_text(player, text, keep_breakpoints)
  local code = el(player, "mp_code")
  if not code then return end
  local proc = open_proc(player)
  local old = code.text
  if old ~= text then
    local step = { replaced = true }
    if not keep_breakpoints then
      step.whole = true
      step.lost = proc and all_breakpoints(proc)
      if proc then proc.breakpoints = nil end -- another program: its lines differ
    end
    record_undo(player, old, text, step)
  end
  put_text(player, code, text, proc)
end

-- Puts another program in the editor (name = nil: code that belongs to no library program), with its own
-- history. If the player left that program with other text, Undo brings that text back.
-- The caller then links the editor to it (set_library_current).
function M.switch_program(player, text, name, shared)
  local code = el(player, "mp_code")
  if not code then return end
  local proc, set = open_proc(player), undo_set(player)
  local before = storage.editor_prev and storage.editor_prev[player.index]
  if before and code.text ~= before then record_undo(player, before, code.text) end -- (its event is still to come)
  -- the program that was there
  local h = set.all[set.key] or undo.new()
  local shown, now = code.text, proc and all_breakpoints(proc)
  h.text, h.points, h.used, h.open = shown, now, game.tick, nil
  local old, old_shared = M.library_current(player)
  local entry = old and library.get(shelf_of(player, old_shared), old)
  local plain = entry and entry.source == h.text and #h.undo + #h.redo == 0 and not (h.points and h.points[1])
  set.all[set.key] = not plain and h or nil
  -- the new one
  set.key = undo_key(name, shared)
  h = set.all[set.key]
  local left, points = h and h.text, h and h.points
  local lost = points
  if h then h.text, h.points = nil, nil end
  if not h and shown == text then points = now elseif left ~= text then points = nil end -- (the same code keeps them)
  if proc then set_breakpoints(proc, points) end
  if left and left ~= text then
    record_undo(player, left, text, { replaced = true, whole = true, lost = lost })
  end
  undo.limit(set.all, set.key)
  put_text(player, code, text, proc)
  M.refresh_undo_buttons(player)
end

-- Undo the last edit of the program in this player's editor, or redo the last undone one.
function M.undo(player, redo)
  local code, proc = el(player, "mp_code"), open_proc(player)
  if not (code and proc) then return end
  if code.text ~= (storage.editor_prev and storage.editor_prev[player.index]) then
    M.on_text_changed(player, code) -- typed just now, and its event is still to come
  end
  local h = undo_history(player)
  if not h then return end
  local old = code.text
  local text, caret, step = undo.step(h, old, redo)
  if not text then return M.refresh_undo_buttons(player) end
  note_typed(player)
  local back, _ = step.lost
  if step.whole then
    step.lost = all_breakpoints(proc)
    proc.breakpoints = nil
  else
    local lines = step.lines or { line_move(old, step.at, step.old, step.new) }
    local first, r, a = lines[1], lines[2], lines[3]
    if not redo then r, a = a, r end
    _, step.lost = move_breakpoints(proc, first, r, a)
  end
  if back and #back > 0 then
    proc.breakpoints = proc.breakpoints or {}
    for _, l in ipairs(back) do proc.breakpoints[l] = true end
  end
  put_text(player, code, text, proc)
  M.refresh_undo_buttons(player)
  code.focus()
  code.select(caret + 1, caret)
  M.scroll_editor_to(player, select(2, text:sub(1, caret):gsub("\n", "")) + 1)
end

M.FRAME, M.SAVE_FRAME = FRAME, SAVE_FRAME
return M
