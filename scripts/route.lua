local Network = require("scripts.network")
local Route = {}

local function next_schedule_record(train)
  local schedule = train.schedule
  if not (schedule and schedule.records and #schedule.records > 0) then return nil end
  local current = schedule.current or 1
  local next_index = current % #schedule.records + 1
  return schedule.records[next_index], next_index
end

function Route.resolve(train, source_portal)
  if not (train and train.valid) then return nil, "Invalid train." end
  if not (source_portal and source_portal.valid and Network.is_departure(source_portal)) then
    return nil, "Train is not stopped at an IPT portal."
  end
  local record, index = next_schedule_record(train)
  if not (record and type(record.station) == "string" and record.station ~= "") then
    return nil, "No next named station in the train schedule."
  end

  local found = {}
  for _, surface in pairs(game.surfaces) do
    for _, stop in pairs(surface.find_entities_filtered{type = "train-stop"}) do
      if stop.valid and stop.name ~= "ipt-depot-proxy" and stop.backer_name == record.station
          and stop.surface.index ~= source_portal.surface.index then
        found[#found + 1] = stop
      end
    end
  end
  table.sort(found, function(a,b)
    if a.surface.name == b.surface.name then return a.unit_number < b.unit_number end
    return a.surface.name < b.surface.name
  end)
  if #found == 0 then
    return nil, "No stop named '" .. record.station .. "' was found on another surface."
  end
  if #found > 1 then
    return nil, "Stop name '" .. record.station .. "' is ambiguous across surfaces; use a unique stop name."
  end
  local target_stop = found[1]
  local target_portal = Network.select_portal(target_stop.surface, target_stop, source_portal.force, "arrival")
  return {
    schedule_index = index,
    station_name = record.station,
    target_stop = target_stop,
    target_portal = target_portal,
    waiting_for_capacity = not target_portal,
    target_surface = target_stop.surface
  }
end

return Route
