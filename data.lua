local ICONS = "__auto-train-manager__/graphics/icons/"

local filters = {
  "straight-rail", "half-diagonal-rail", "curved-rail-a", "curved-rail-b",
  "legacy-straight-rail", "legacy-curved-rail",
  "elevated-straight-rail", "elevated-half-diagonal-rail",
  "elevated-curved-rail-a", "elevated-curved-rail-b", "rail-ramp",
  "rail-signal", "rail-chain-signal", "train-stop",
}

data:extend({
  {
    type = "selection-tool",
    name = "atm-signal-planner",
    icon = ICONS .. "signal-planner.png",
    icon_size = 64,
    flags = { "only-in-cursor", "not-stackable", "spawnable" },
    hidden = true,
    subgroup = "tool",
    order = "z[atm-signal-planner]",
    stack_size = 1,
    skip_fog_of_war = false,
    select = {
      border_color = { 71, 255, 73 },
      cursor_box_type = "copy",
      mode = { "any-entity", "same-force" },
      entity_type_filters = filters,
    },
    alt_select = {
      border_color = { 255, 60, 60 },
      cursor_box_type = "not-allowed",
      mode = { "any-entity", "same-force" },
      entity_type_filters = filters,
    },
  },
  {
    type = "shortcut",
    name = "atm-give-planner",
    order = "b[blueprints]-z[atm-signal-planner]",
    action = "spawn-item",
    item_to_spawn = "atm-signal-planner",
    associated_control_input = "atm-give-planner",
    icon = ICONS .. "shortcut-x56.png",
    icon_size = 56,
    small_icon = ICONS .. "shortcut-x24.png",
    small_icon_size = 24,
  },
  {
    type = "custom-input",
    name = "atm-give-planner",
    key_sequence = "ALT + S",
    consuming = "game-only",
  },
})
