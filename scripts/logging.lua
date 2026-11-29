local Logging = {}
local Display = require("scripts.display")
local output_metrics = {}
local function record_cost(kind, profiler, messages)
  if not profiler then return end
  profiler.stop()
  local metric = output_metrics[kind]
  if not metric then
    metric = {total=profiler, calls=0, messages=0}
    output_metrics[kind] = metric
  else
    metric.total.add(profiler)
  end
  metric.calls = metric.calls + 1
  metric.messages = metric.messages + messages
end
local ranks = {off=0, error=1, warning=2, info=3, debug=4}

local function allows(configured, level)
  return ranks[level] and ranks[level] > 0 and (ranks[configured] or 2) >= ranks[level]
end

function Logging.file_level()
  return settings.startup["ipt-log-level"].value
end

function Logging.file(level, text)
  if allows(Logging.file_level(), level) then
    local profiler = Logging.profile_start()
    log("[IPT " .. string.upper(level) .. "] " .. tostring(text))
    record_cost("file", profiler, 1)
  end
end

function Logging.chat(level, text)
  local profiler = Logging.profile_start()
  local recipients = 0
  for _, player in pairs(game.connected_players) do
    local configured = settings.get_player_settings(player)["ipt-chat-level"].value
    if allows(configured, level) then
      player.print(Display.icons_only(text))
      recipients = recipients + 1
    end
  end
  record_cost("chat", profiler, recipients)
end

function Logging.issue(key, owner, level, text)
  local issues = storage.ipt.issues or {}
  storage.ipt.issues = issues
  if issues[key] and issues[key].text == text then return end
  issues[key] = {owner=owner, text=text}
  Logging.file(level,text)
  Logging.chat(level,text)
end

function Logging.clear_issue(key)
  if storage.ipt.issues then storage.ipt.issues[key] = nil end
end

function Logging.prune_issues()
  for key, issue in pairs(storage.ipt.issues or {}) do
    if not issue.owner.valid then storage.ipt.issues[key] = nil end
  end
end

function Logging.debug_enabled()
  if allows(Logging.file_level(), "debug") then return true end
  for _, player in pairs(game.connected_players) do
    if allows(settings.get_player_settings(player)["ipt-chat-level"].value, "debug") then return true end
  end
  return false
end

function Logging.profile_start()
  if Logging.file_level() == "debug" then return helpers.create_profiler() end
end

function Logging.profile_finish(profiler, label)
  if not profiler then return end
  profiler.stop()
  -- Timings are output only; never use wall-clock measurements for simulation decisions.
  log({"", "[IPT DEBUG] "..label.." elapsed=", profiler})
end

function Logging.report_costs()
  for _, kind in ipairs({"file", "chat"}) do
    local metric = output_metrics[kind]
    if metric then
      log({"", "[IPT DEBUG] output="..kind.." calls="..metric.calls.." messages="..metric.messages.." elapsed=", metric.total})
    end
  end
  output_metrics = {}
end

return Logging
