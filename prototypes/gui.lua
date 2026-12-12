-- Fonts and GUI styles for the code editor.
data:extend({
  { type = "font", name = "macroprocessor-mono", from = "default-mono", size = 14 },
})

local styles = data.raw["gui-style"].default

styles.macroprocessor_code_textbox = {
  type = "textbox_style",
  parent = "textbox",
  font = "macroprocessor-mono",
  rich_text_setting = "disabled",
  width = 720,
  height = 360,
}

-- Console: a scroll pane of one label per line, so new lines are appended
-- without resetting the scroll position (setting a text-box's text does).
styles.macroprocessor_log_pane = {
  type = "scroll_pane_style",
  parent = "deep_scroll_pane",
  width = 720,
  height = 360,
  padding = 4,
  vertical_flow_style = { type = "vertical_flow_style", vertical_spacing = 0 },
}

styles.macroprocessor_log_line = {
  type = "label_style",
  parent = "label",
  font = "macroprocessor-mono",
  rich_text_setting = "disabled",
  single_line = true,
}

styles.macroprocessor_console_textfield = {
  type = "textbox_style",
  parent = "textbox",
  font = "macroprocessor-mono",
  rich_text_setting = "disabled",
  width = 720,
}
