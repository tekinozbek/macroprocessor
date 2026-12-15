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
})
