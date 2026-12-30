data:extend({
  {
    type = "int-setting",
    name = "macroprocessor-instructions-per-tick",
    setting_type = "runtime-global",
    default_value = 32,
    minimum_value = 1,
    maximum_value = 1000,
    order = "a",
  },
  {
    -- auto-indent, Backspace by indent and tabs to spaces rewrite the editor text from the
    -- game state, which in laggy multiplayer can overwrite keys typed in the meantime
    type = "bool-setting",
    name = "macroprocessor-editor-assist",
    setting_type = "runtime-per-user",
    default_value = true,
    order = "b",
  },
  {
    -- console time stamps: elapsed game time [HH:MM:SS] or the raw game tick
    type = "string-setting",
    name = "macroprocessor-console-time",
    setting_type = "runtime-per-user",
    default_value = "game-time",
    allowed_values = { "game-time", "ticks" },
    order = "c",
  },
  {
    -- spaces per indentation level for the editor's auto-indent, tabs and Backspace
    type = "int-setting",
    name = "macroprocessor-indent-width",
    setting_type = "runtime-per-user",
    default_value = 4,
    minimum_value = 1,
    maximum_value = 8,
    order = "b2",
  },
  {
    -- when on, only admins can save, deploy, share or delete programs in the Shared library
    type = "bool-setting",
    name = "macroprocessor-shared-admins-only",
    setting_type = "runtime-global",
    default_value = false,
    order = "a2",
  },
  {
    -- an alert when a program of the force stops on an error or a failed assert
    type = "bool-setting",
    name = "macroprocessor-alerts",
    setting_type = "runtime-per-user",
    default_value = true,
    order = "d",
  },
  {
    -- a sound with these alerts
    type = "bool-setting",
    name = "macroprocessor-alert-sound",
    setting_type = "runtime-per-user",
    default_value = true,
    order = "d2",
  },
})
