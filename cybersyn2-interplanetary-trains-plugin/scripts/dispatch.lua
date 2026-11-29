local Network = require("scripts.network")
local Logging = require("scripts.logging")
local Dispatch = {}
local interface = "cybersyn2"
local topology_name = "Interplanetery Train Portals"
local HOLD_TICKS = 4294967295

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

local function veto(_, _, _, stock, home_index, provider, requester)
  if not (stock and stock.valid and provider and provider.valid and requester and requester.valid) then return end
  if stock.surface == provider.surface and provider.surface == requester.surface
      and requester.surface.index == home_index then return end
  if not (topology_for(stock) and topology_for(provider) and topology_for(requester)) then return end
  local home = game.get_surface(home_index)
  return not home or not can_cross(stock, provider) or not can_cross(provider, requester)
    or not can_cross(requester, {surface = home, force = stock.force})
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

local function route_callback(delivery_id, direction, _, vehicle_id, train, stock, home_index, _, target)
  if not (train and train.valid and stock and stock.valid) then return false end
  local depot = depot_record(train)
  if not depot or not train.group then return false end
  if direction == "complete" then
    if stock.surface.index == home_index then return false end
    local home = game.get_surface(home_index)
    if not home then return false end
    target = depot_on_home_surface(depot, stock.force, home)
  elseif direction ~= "pickup" and direction ~= "dropoff" then
    return false
  end
  if not (target and target.valid and target.connected_rail) or stock.surface == target.surface then return false end
  if not topology_for(stock) or not topology_for(target) or not can_cross(stock, target) then return false end

  local source = Network.select_portal(stock.surface, stock, stock.force, "departure", train, true)
  if not source then return false end
  local pending = transits()
  if pending[train.id] then return false end
  pending[train.id] = {
    train = train, delivery_id = delivery_id, vehicle_id = vehicle_id,
    previous_group = train.group, depot = depot, interrupts = train.get_schedule().get_interrupts(),
    source = source, target = target, started = game.tick
  }
  train.group = nil
  train.schedule = {
    current = 1,
    records = {
      {station = source.backer_name, wait_conditions = {{type = "time", ticks = HOLD_TICKS}}},
      {station = target.backer_name}
    }
  }
  return true
end

remote.add_interface("cybersyn2-interplanetary-trains-plugin", {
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
  local arrival = Network.select_portal(target.surface, target, source.force, "arrival")
  return {
    schedule_index = 2, station_name = target.backer_name, target_stop = target,
    target_portal = arrival, target_surface = target.surface, waiting_for_capacity = not arrival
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
  new_train.manual_mode = false
  local result = remote.call(interface, "query", {type = "vehicles", luatrain_ids = {new_train.id}})
  local vehicle = result.data and result.data[1]
  if not vehicle or vehicle.id ~= transit.vehicle_id then
    return false, "Cybersyn 2 did not attach the replacement train to the original vehicle."
  end
  Network.mark_used(transit.source)
  return true
end

function Dispatch.check_pending()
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
