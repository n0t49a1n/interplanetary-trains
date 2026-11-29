local Network = require("scripts.network")
local Logging = require("scripts.logging")
local Power = require("scripts.portal-power")
local Dispatch = {}
local interface = "cybersyn2"
local topology_name = "Interplanetery Train Portals"
local HOLD_TICKS = 4294967295
local STAGING_STOP = "IPT Staging"

local function transits()
  local ipt = storage.ipt
  ipt.cs2_transits = ipt.cs2_transits or {}
  return ipt.cs2_transits
end

local function stock_of(train)
  if train and train.valid then return train.front_stock or train.back_stock end
end

local function topology_for(entity)
  local ipt = storage.ipt
  if entity and entity.valid and ipt and ipt.cs2_surfaces and ipt.cs2_surfaces[entity.surface.index] then
    return ipt.cs2_topology
  end
end

function Dispatch.sync()
  local ipt = storage.ipt
  local roles = {}
  for _, entry in pairs(ipt.portals) do
    local portal = entry.entity
    if portal.valid and portal.connected_rail then
      local index = portal.surface.index
      roles[index] = roles[index] or {}
      roles[index][entry.role] = true
    end
  end
  local indices, surfaces = {}, {}
  for index, role in pairs(roles) do
    if role.arrival and role.departure then
      indices[#indices + 1] = index
      surfaces[index] = true
    end
  end
  table.sort(indices)
  -- CS2 prunes unused topologies when it recomputes assignments.
  local topology = remote.call(interface, "get_topology_id", topology_name)
  local signature = table.concat(indices, ",")
  if topology and ipt.cs2_topology == topology and ipt.cs2_signature == signature then return end
  if #indices == 0 and not topology and not ipt.cs2_topology then return end
  topology = topology or remote.call(interface, "get_or_create_topology", topology_name, indices)
  remote.call(interface, "set_topology_surface_indices", topology, indices)
  ipt.cs2_topology, ipt.cs2_surfaces, ipt.cs2_signature = topology, surfaces, signature
  remote.call(interface, "retopologize")
  if #indices == 0 then
    ipt.cs2_topology = nil
  elseif not remote.call(interface, "get_topology_id", topology_name) then
    ipt.cs2_topology = remote.call(interface, "get_or_create_topology", topology_name, indices)
  end
end

local function can_cross(from, to)
  return from.force == to.force and (from.surface == to.surface or Network.route_capacity(from, to) > 0)
end

local function pickup_available(stop)
  local reservations = storage.ipt.cs2_pickups
  local reservation = reservations and reservations[stop.unit_number]
  return not (reservation and reservation.train.valid)
    and not stop.get_stopped_train() and stop.trains_count < stop.trains_limit
end

local function veto(_, _, _, stock, home_index, provider, requester)
  if not (stock and stock.valid and provider and provider.valid and requester and requester.valid) then return end
  if stock.surface == provider.surface and provider.surface == requester.surface
      and requester.surface.index == home_index then return end
  if not (topology_for(stock) and topology_for(provider) and topology_for(requester)) then return end
  local home = game.get_surface(home_index)
  if not home or not can_cross(stock, provider) or not can_cross(provider, requester)
      or not can_cross(requester, {surface = home, force = stock.force}) then return true end
  if stock.surface ~= provider.surface then
    local train = stock.train
    return not pickup_available(provider) or not train
      or not Network.select_portal(stock.surface, stock, stock.force, "departure", train, true)
  end
end

local function depot_record(train)
  local schedule = train.schedule
  for _, record in ipairs(schedule and schedule.records or {}) do
    if record.station and not record.temporary then return record end
  end
end

local function depot_on_home_surface(record, force, home)
  local stops = game.train_manager.get_train_stops{station_name = record.station, surface = home, force = force}
  table.sort(stops, function(a,b) return a.unit_number < b.unit_number end)
  for _, stop in ipairs(stops) do
    if stop.connected_rail then return stop end
  end
end

local function staging_stop(train, stock)
  local stops = game.train_manager.get_train_stops{
    station_name = STAGING_STOP, surface = stock.surface, force = stock.force
  }
  table.sort(stops, function(a, b) return a.unit_number < b.unit_number end)
  for _, stop in ipairs(stops) do
    if stop.trains_count < stop.trains_limit and Network.can_path_to_stop(train, stop) then return stop end
  end
end

local function hold_order(stop)
  return {station = stop.backer_name, wait_conditions = {{type = "time", ticks = HOLD_TICKS}}}
end

local function ready_departure(train, stock, target, direction)
  if not can_cross(stock, target) then return end
  if direction == "pickup" then
    if not pickup_available(target) then return end
    for _, transit in pairs(transits()) do
      if transit.target == target then return end
    end
  end
  local arrival = Network.select_portal(target.surface, target, stock.force, "arrival")
  if not arrival or not Power.ready(arrival) then return end
  local source = Network.select_portal(stock.surface, stock, stock.force, "departure", train, false)
  if source and Power.ready(source) then return source end
end

local function start_route(delivery_id, job)
  local train = job.train
  local stock = stock_of(train)
  if not stock or train.manual_mode then return false, "train is unavailable or in manual mode" end
  local depot = job.depot or depot_record(train)
  local group = job.previous_group or train.group
  if not depot or not group then
    return false, "train needs a Cybersyn 2 group with a permanent depot order"
  end
  local target = job.target
  if job.home and job.home.valid then target = depot_on_home_surface(depot, stock.force, job.home) end
  if not (target and target.valid and target.connected_rail) then
    return false, "destination station needs connected rails"
  end
  local station = train.station
  if job.staging and job.staging.valid and job.staging.connected_rail
      and not (station and station.backer_name == STAGING_STOP) then
    return false, "train is approaching staging"
  end

  local source = ready_departure(train, stock, target, job.direction)
  if not source then
    if job.depot then return false, "staged until a portal route is available" end
    local staging = staging_stop(train, stock)
    if staging then
      job.staging = staging
      job.depot, job.previous_group, job.interrupts = depot, group, train.get_schedule().get_interrupts()
      train.group = nil
      train.schedule = {current = 1, records = {hold_order(staging)}}
      return false, "train queued at " .. STAGING_STOP
    end
    if not can_cross(stock, target) then
      return false, "no enabled portal pair from " .. stock.surface.name .. " to " .. target.surface.name
    end
    source = Network.select_portal(stock.surface, stock, stock.force, "departure", train, true)
  end
  if not source then return false, "no departure portal reachable on " .. stock.surface.name end
  local pending = transits()
  if pending[train.id] then return false, "train already has a portal route" end
  pending[train.id] = {
    train = train, delivery_id = delivery_id, vehicle_id = job.vehicle_id, direction = job.direction,
    previous_group = group, depot = depot, interrupts = job.interrupts or train.get_schedule().get_interrupts(),
    source = source, target = target, started = game.tick
  }
  train.group = nil
  train.schedule = {
    current = 1,
    records = {
      hold_order(source),
      {station = target.backer_name}
    }
  }
  return true
end

local function route_callback(delivery_id, direction, topology_id, vehicle_id, train, stock, home_index, _, target)
  if not (train and train.valid and stock and stock.valid) then return false end
  local home = direction == "complete" and game.get_surface(home_index) or nil
  local target_surface = home or (target and target.valid and target.surface)
  if not target_surface or stock.surface == target_surface then return false end
  local ipt = storage.ipt
  if topology_id ~= ipt.cs2_topology
      and not (topology_for(stock) and ipt.cs2_surfaces[target_surface.index]) then return false end

  local job = {train = train, vehicle_id = vehicle_id, direction = direction, target = target, home = home}
  local started, why = start_route(delivery_id, job)
  if not started then
    -- Claim even a temporarily blocked leg so CS2 cannot insert a rail
    -- from a different surface into the train's native schedule.
    ipt.cs2_waiting = ipt.cs2_waiting or {}
    ipt.cs2_waiting[delivery_id] = job
    Logging.issue("cs2:" .. delivery_id, train, "warning", "[IPT] Delivery " .. delivery_id .. " waiting: " .. why)
  end
  return true
end

remote.add_interface("cybersyn2-interplanetary-trains", {
  route = route_callback,
  veto = veto,
  node_topology = function(_, stop) return topology_for(stop) end,
  vehicle_topology = function(_, train) return topology_for(stock_of(train)) end
})

function Dispatch.transit(id)
  return transits()[id]
end

function Dispatch.managed(id)
  local result = remote.call(interface, "query", {type = "vehicles", luatrain_ids = {id}})
  return result.data and result.data[1] ~= nil
end

function Dispatch.resolve(source, transit)
  if source ~= transit.source or not transit.target.valid or not transit.target.connected_rail then
    return nil, "The Cybersyn 2 portal route lost its assigned stop."
  end
  local target = transit.target
  local waiting_for_pickup = transit.direction == "pickup" and not pickup_available(target)
  local arrival = Network.select_portal(target.surface, target, source.force, "arrival")
  return {
    schedule_index = 2, station_name = target.backer_name, target_stop = target,
    target_portal = arrival, target_surface = target.surface, waiting_for_capacity = not arrival,
    waiting_for_pickup = waiting_for_pickup
  }
end

local function restore_group(train, transit)
  train.schedule = nil
  train.group = transit.previous_group
  local schedule = train.get_schedule()
  -- A native group can disappear when its last train leaves for a portal.
  if schedule.get_record_count() == 0 then
    schedule.add_record(transit.depot)
    schedule.set_interrupts(transit.interrupts)
  end
end

function Dispatch.finish(old_id, new_train, transit)
  transits()[old_id] = nil
  restore_group(new_train, transit)
  local err = remote.call(interface, "route_plugin_handoff", transit.delivery_id, new_train)
  if err then return false, err.message or err.code end
  local result = remote.call(interface, "query", {type = "vehicles", luatrain_ids = {new_train.id}})
  local vehicle = result.data and result.data[1]
  if not vehicle or vehicle.id ~= transit.vehicle_id then
    return false, "Cybersyn 2 did not attach the replacement train to the original vehicle."
  end
  if transit.direction == "pickup" then
    local ipt = storage.ipt
    ipt.cs2_pickups = ipt.cs2_pickups or {}
    ipt.cs2_pickups[transit.target.unit_number] = {
      train = new_train, target = transit.target, delivery_id = transit.delivery_id
    }
  end
  if transit.direction == "complete"
      or (not transit.direction and transit.target.backer_name == transit.depot.station) then
    new_train.manual_mode = false
  else
    local ipt = storage.ipt
    ipt.cs2_arriving = ipt.cs2_arriving or {}
    ipt.cs2_arriving[new_train.id] = {
      train = new_train, target = transit.target, delivery_id = transit.delivery_id
    }
  end
  Network.mark_used(transit.source)
  return true
end

function Dispatch.release_arrivals()
  local arriving = storage.ipt.cs2_arriving
  if not arriving then return end
  for id, arrival in pairs(arriving) do
    local train, target = arrival.train, arrival.target
    if not train.valid or not train.manual_mode then
      arriving[id] = nil
    else
      local schedule = train.get_schedule()
      local record = schedule.get_record({schedule_index = schedule.current})
      if target.valid and record and record.temporary
          and ((record.rail and record.rail == target.connected_rail) or record.station == target.backer_name) then
        arriving[id] = nil
        train.manual_mode = false
      elseif game.tick % 60 == 0 then
        local result = remote.call(interface, "query", {type = "deliveries", ids = {arrival.delivery_id}})
        local delivery = result.data and result.data[1]
        if not delivery or delivery.state == "failed" or delivery.state == "completed" then
          arriving[id] = nil
          Logging.issue(id, train, "warning", "[IPT] Train " .. id .. " held at arrival after its Cybersyn 2 delivery ended.")
        end
      end
    end
  end
  if not next(arriving) then storage.ipt.cs2_arriving = nil end
end

function Dispatch.check_pending()
  for id, reservation in pairs(storage.ipt.cs2_pickups or {}) do
    local train, target = reservation.train, reservation.target
    if not train.valid or not target.valid then
      storage.ipt.cs2_pickups[id] = nil
    elseif train.station == target then
      -- Factorio now counts the train at the loader.
      storage.ipt.cs2_pickups[id] = nil
    elseif game.tick % 60 == 0 then
      local result = remote.call(interface, "query", {type = "deliveries", ids = {reservation.delivery_id}})
      local delivery = result.data and result.data[1]
      if not delivery or delivery.state == "failed" or delivery.state == "completed"
          or delivery.state == "wait_to" or delivery.state == "to_to" or delivery.state == "at_to" then
        storage.ipt.cs2_pickups[id] = nil
      end
    end
  end
  local waiting = storage.ipt.cs2_waiting
  local queued = {}
  for id in pairs(waiting or {}) do queued[#queued + 1] = id end
  table.sort(queued)
  for _, id in ipairs(queued) do
    local job = waiting[id]
    local query = remote.call(interface, "query", {type = "deliveries", ids = {id}})
    local delivery = query.data and query.data[1]
    if not delivery or delivery.state ~= "plugin_handoff" then
      waiting[id] = nil
      if job.depot and job.train.valid then restore_group(job.train, job) end
    elseif not job.train.valid then
      waiting[id] = nil
      remote.call(interface, "route_plugin_handoff", id)
      remote.call(interface, "fail_delivery", id, "Portal train was removed")
    elseif start_route(id, job) then
      waiting[id] = nil
    end
    if not waiting[id] then Logging.clear_issue("cs2:" .. id) end
  end
  local pending = transits()
  for id, transit in pairs(pending) do
    local train = transit.train
    if not train.valid or train.manual_mode or not transit.source.valid or not transit.target.valid then
      pending[id] = nil
      if train.valid then
        train.manual_mode = true
        restore_group(train, transit)
      end
      remote.call(interface, "route_plugin_handoff", transit.delivery_id, train.valid and train or nil)
      remote.call(interface, "fail_delivery", transit.delivery_id, "IPT portal transit cancelled")
      Logging.file("warning", "[IPT] Cancelled portal transit for Cybersyn 2 delivery " .. transit.delivery_id)
    end
  end
end

return Dispatch
