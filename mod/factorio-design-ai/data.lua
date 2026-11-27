data:extend({
  {
    type = "shortcut",
    name = "fda-toggle",
    action = "lua",
    order = "z[fda]",
    associated_control_input = "fda-toggle",
    icon = "__base__/graphics/icons/electronic-circuit.png",
    icon_size = 64,
    small_icon = "__base__/graphics/icons/electronic-circuit.png",
    small_icon_size = 64,
  },
  {
    type = "custom-input",
    name = "fda-toggle",
    key_sequence = "CONTROL + SHIFT + F",
    consuming = "none",
  },
})
