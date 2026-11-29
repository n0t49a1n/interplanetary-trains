local modes = {
  cheap = {name="cheap", megawatts=20, megajoules=100},
  normal = {name="normal", megawatts=30, megajoules=300},
  expensive = {name="expensive", megawatts=100, megajoules=1000}
}

return function()
  local selected = settings.startup["ipt-portal-mode"]
  return modes[selected and selected.value or "normal"]
end
