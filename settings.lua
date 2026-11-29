data:extend({
  {
    type = "string-setting",
    name = "ipt-portal-mode",
    setting_type = "startup",
    default_value = "normal",
    allowed_values = {"cheap", "normal", "expensive"},
    order = "a[ipt]-c[mode]"
  },
  {
    type = "string-setting",
    name = "ipt-log-level",
    setting_type = "startup",
    default_value = "warning",
    allowed_values = {"off", "error", "warning", "info", "debug"},
    order = "a[ipt]-a[logging]"
  },
  {
    type = "string-setting",
    name = "ipt-chat-level",
    setting_type = "runtime-per-user",
    default_value = "warning",
    allowed_values = {"off", "error", "warning", "info", "debug"},
    order = "a[ipt]-b[chat]"
  }
})
