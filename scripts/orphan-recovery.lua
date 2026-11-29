local Network = require("scripts.network")
local Recovery = {}

-- Match only the abandoned OUT -> unload -> depot schedule. Preserve player orders.
local function depot_order(train)
  local schedule = train.schedule
  if not schedule or schedule.group and schedule.group ~= "" then return end
  local current = schedule.current
  local records = schedule.records
  if #records ~= current + 2 then return end
  for i=1,#records-1 do if not records[i].temporary then return end end
  local out, unload, depot = records[current], records[current+1], records[current+2]
  if not out.station or not out.station:match("^OUT %(%d+%)$") or not unload.station
    or depot.temporary or not depot.station then return end
  for _, wait in ipairs(unload.wait_conditions or {}) do
    if wait.type == "empty" then return depot end
  end
end

function Recovery.try(train, assigned_id)
  if not (train and train.valid and train.manual_mode and train.speed == 0) then return false end
  local depot = depot_order(train)
  if not depot or train.get_item_count() ~= 0 or next(train.get_fluid_contents()) then return false end
  if not (remote.interfaces.cybersyn and remote.interfaces.cybersyn.get_train and remote.interfaces.cybersyn.get_depot) then return false end
  if remote.call("cybersyn","get_train",train.id) then return false end
  local stock = train.front_stock
  local stops = game.train_manager.get_train_stops{station_name=depot.station, surface=stock.surface, force=stock.force}
  local reachable = false
  for _, stop in pairs(stops) do
    local registered = remote.call("cybersyn","get_depot",stop.unit_number)
    if not registered or registered.entity_stop ~= stop then return false end
    if (not assigned_id or assigned_id == stop.unit_number) and Network.can_path_to_stop(train,stop) then reachable = true end
  end
  if not reachable then return false end
  local schedule = train.schedule
  schedule.records = {depot}
  schedule.current = 1
  train.schedule = schedule
  train.manual_mode = false
  return true
end

function Recovery.removed(event)
  local old = event.old_train
  local train = old and old.entity
  if not (train and train.valid and old.depot_id and not old.se_is_being_teleported and not train.manual_mode
    and depot_order(train)) then return end
  local pending = storage.ipt.orphan_checks or {}
  storage.ipt.orphan_checks = pending
  pending[event.old_train_id] = {train=train, depot=old.depot_id}
end

function Recovery.check()
  local pending = storage.ipt.orphan_checks
  if not pending then return end
  storage.ipt.orphan_checks = nil
  for id, job in pairs(pending) do
    if Recovery.try(job.train,job.depot) then log("[IPT] Returned empty train "..id.." to depot after Cybersyn removed its delivery.") end
  end
end

return Recovery
