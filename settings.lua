data:extend({
  {
    type = "int-setting",
    name = "atm-default-train-length",
    setting_type = "runtime-global",
    default_value = 4,
    minimum_value = 1,
    maximum_value = 50,
    order = "a",
  },
  {
    type = "int-setting",
    name = "atm-train-length-override",
    setting_type = "runtime-global",
    default_value = 0,
    minimum_value = 0,
    maximum_value = 50,
    order = "b",
  },
  {
    type = "double-setting",
    name = "atm-block-margin",
    setting_type = "runtime-global",
    default_value = 2,
    minimum_value = 0,
    order = "c",
  },
})
