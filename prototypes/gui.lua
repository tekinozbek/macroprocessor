-- Fonts and GUI styles for the code editor.
data:extend({
  { type = "font", name = "macroprocessor-mono", from = "default-mono", size = 14 },
})

-- Icons for the Library and console buttons, and for Run / Pause / Stop / Reset
-- (graphics/generate.py)
for _, kind in ipairs({ "add", "rename", "delete", "share", "follow", "clear", "undo", "redo", "copy", "book" }) do
  data:extend({ {
    type = "sprite", name = "macroprocessor-tool-" .. kind,
    filename = "__macroprocessor__/graphics/icons/tool-" .. kind .. ".png",
    size = 32, flags = { "gui-icon" },
  } })
end
for _, kind in ipairs({ "run", "pause", "step", "stop", "reset" }) do
  data:extend({ {
    type = "sprite", name = "macroprocessor-media-" .. kind,
    filename = "__macroprocessor__/graphics/icons/media-" .. kind .. ".png",
    size = 32, flags = { "gui-icon" },
  } })
end

local styles = data.raw["gui-style"].default

-- Width of the editor, console and prompt: 80 columns of code (script/gui.lua VIEW_W)
local VIEW_W = 752

-- Editor: a scroll pane holding the line-number gutter and the code text box
-- side by side. The text box is sized to its text (script/gui.lua fit_code),
-- so it never scrolls by itself and the pane scrolls both together.
styles.macroprocessor_editor_pane = {
  type = "scroll_pane_style",
  parent = "deep_scroll_pane",
  width = VIEW_W,
  height = 360,
  padding = 0,
  extra_padding_when_activated = 0,
  horizontal_flow_style = { type = "horizontal_flow_style", horizontal_spacing = 0 },
}

styles.macroprocessor_code_textbox = {
  type = "textbox_style",
  parent = "textbox",
  font = "macroprocessor-mono",
  rich_text_setting = "disabled",
  minimal_height = 0,
}

styles.macroprocessor_gutter = {
  type = "vertical_flow_style",
  vertical_spacing = 0,
}

styles.macroprocessor_gutter_label = {
  type = "label_style",
  parent = "label",
  font = "macroprocessor-mono",
  font_color = { 140, 140, 140 },
  rich_text_setting = "enabled", -- the breakpoint dot and the paused / error mark are coloured
  horizontal_align = "right",
  single_line = true,
  padding = 0,
}

-- Console: a scroll pane around one read-only text box (macroprocessor_log_textbox below), so
-- the whole console can be selected and copied.
styles.macroprocessor_log_pane = {
  type = "scroll_pane_style",
  parent = "deep_scroll_pane",
  width = VIEW_W,
  height = 360,
  padding = 4,
  vertical_flow_style = { type = "vertical_flow_style", vertical_spacing = 0 },
}

-- The console's text: one read-only text box inside macroprocessor_log_pane, with no frame of
-- its own, so it looks like plain lines but can be selected and copied (script/gui.lua)
styles.macroprocessor_log_textbox = {
  type = "textbox_style",
  parent = "macroprocessor_code_textbox",
  default_background = {},
  active_background = {},
  disabled_background = {},
  selection_background_color = { 241, 190, 100 },
  -- a read-only text box would draw its text greyed out; keep it like the old label lines
  font_color = { 1, 1, 1 },
  disabled_font_color = { 1, 1, 1 },
}

styles.macroprocessor_log_line = {
  type = "label_style",
  parent = "label",
  font = "macroprocessor-mono",
  rich_text_setting = "disabled",
  single_line = true,
}

-- help() headings (console lines starting with "\1", see script/help.lua)
styles.macroprocessor_log_heading = {
  type = "label_style",
  parent = "macroprocessor_log_line",
  font_color = { 255, 230, 192 },
}

-- Debug pane (right of the editor)
styles.macroprocessor_debug_pane = {
  type = "scroll_pane_style",
  parent = "deep_scroll_pane",
  padding = 4,
  vertical_flow_style = { type = "vertical_flow_style", vertical_spacing = 0 },
}

-- Debug pane lines. They show the program's own values, so rich text is off: a string
-- such as "[img=...]" in a variable is shown as typed.
styles.macroprocessor_debug_line = {
  type = "label_style",
  parent = "label",
  rich_text_setting = "disabled",
  single_line = false,
  width = 260 - 24 - 8 - 12, -- the Debug pane's width, less its padding and scroll bar
}
-- The name in a row of the Debug pane, left of its value.
styles.macroprocessor_debug_name = {
  type = "label_style",
  parent = "label",
  rich_text_setting = "disabled",
  font_color = { 170, 170, 170 },
}
-- Whose variables come next: a function call's, or the globals.
styles.macroprocessor_debug_sub = {
  type = "label_style",
  parent = "macroprocessor_debug_line",
  font = "default-semibold",
}

-- A row of the Library lists: the game's list-box item, and on top of its right end the number of
-- processors that run the program. (A list-box can't show a second text in a row.) The label's margins
-- and width add up to 0, so the item is as wide as the list.
styles.macroprocessor_library_item = {
  type = "button_style",
  parent = "list_box_item",
  height = 28, -- the lines drawn in an empty list are this far apart
  horizontally_stretchable = "on",
  horizontally_squashable = "on",
}
styles.macroprocessor_library_count = {
  type = "label_style",
  parent = "label",
  font = "default-listbox",
  width = 40,
  height = 28,
  left_margin = -48,
  right_margin = 8,
  horizontal_align = "right",
  vertical_align = "center",
}
-- The same for a word (the My blueprints list).
styles.macroprocessor_library_state = {
  type = "label_style",
  parent = "macroprocessor_library_count",
  width = 60,
  left_margin = -68,
}

-- The status line's detail: an error message, which can quote the program's text, so
-- rich text is off (the coloured state before it is a separate label).
styles.macroprocessor_status_detail = {
  type = "label_style",
  parent = "label",
  rich_text_setting = "disabled",
  single_line = false,
  font_color = { 255, 90, 80 },
}

styles.macroprocessor_console_textfield = {
  type = "textbox_style",
  parent = "textbox",
  font = "macroprocessor-mono",
  rich_text_setting = "disabled",
  width = VIEW_W,
}
