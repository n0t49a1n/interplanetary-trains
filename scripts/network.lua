local PortalColors = require("scripts.portal-colors")
local Network = {}
local Capacity = require("scripts.portal-capacity")
local Power = require("scripts.portal-power")
local TYPES = {
  ["ipt-departure-portal"] = "departure",
  ["ipt-arrival-portal"] = "arrival"
}
local NAMES = {"ipt-departure-portal", "ipt-arrival-portal"}

function Network.role(entity)
  return entity and TYPES[entity.name] or nil
end
function Network.is_portal(entity) return Network.role(entity) ~= nil end
function Network.is_departure(entity)
  local role=Network.role(entity)
  return role == "departure"
end
function Network.is_arrival(entity)
  local role=Network.role(entity)
  return role == "arrival"
end
local function registry()
  storage.ipt = storage.ipt or {}
  storage.ipt.portals = storage.ipt.portals or {}
  return storage.ipt.portals
end

local function channel_for(entity)
  return entity.surface.name
end

local function name_for(entity)
  local role=Network.role(entity)
  if role=="departure" then return "OUT ("..entity.unit_number..")" end
  if role=="arrival" then return "IN ("..entity.unit_number..")" end
  return nil
end

-- A portal provides one physical landing or departure slot.
local function apply_defaults(entity)
  local control = entity.get_control_behavior()
  if control and control.set_trains_limit then control.set_trains_limit = false end
  if entity.trains_limit ~= 1 then entity.trains_limit = 1 end
end

function Network.route_capacity(provider, requester)
  local outs, ins = 0, 0
  for _, entry in pairs(registry()) do
    local portal = entry.entity
    if portal and portal.valid and portal.force == provider.force and portal.connected_rail and portal.connected_rail.valid then
      local control = portal.get_control_behavior()
      if not (control and control.disabled) and portal.trains_limit > 0 then
        if portal.surface.index == provider.surface.index and Network.is_departure(portal) then outs = outs + 1 end
        if portal.surface.index == requester.surface.index and Network.is_arrival(portal) then ins = ins + 1 end
      end
    end
  end
  return math.min(outs, ins)
end

function Network.is_portal_order(record, surface, departure_only)
  local name = record and record.station
  if type(name) ~= "string" then return false end
  if name:sub(1,6) == "IPT / " then
    if not surface then return true end
    local old_prefix = "IPT / "..surface.name.." / "
    local out_prefix = "IPT / OUT / "..surface.name.." / "
    return name:sub(1,#old_prefix)==old_prefix or name:sub(1,#out_prefix)==out_prefix
  end
  local role, id = name:match("^(%u+) %((%d+)%)$")
  if role ~= "IN" and role ~= "OUT" then return false end
  local registered = registry()[tonumber(id)]
  local portal = registered and registered.entity
  if not (portal and portal.valid) then
    -- An older save may still contain our temporary order after the portal
    -- was mined. Preserve permanent orders and any stop still using the name.
    local waits = record.wait_conditions
    local wait = waits and #waits == 1 and waits[1]
    if role ~= "OUT" or not record.temporary or not wait or wait.type ~= "time"
      or (wait.ticks ~= 1 and wait.ticks ~= 4294967295) then return false end
    return #game.train_manager.get_train_stops{station_name=name} == 0
  end
  return portal and portal.valid and name_for(portal) == name
    and (not surface or portal.surface.index == surface.index)
    and (not departure_only or Network.is_departure(portal)) or false
end

local function record_for(entity)
  local previous = registry()[entity.unit_number]
  return {
    last_used = previous and previous.last_used,
    defaults_initialized = true,
    unit_number = entity.unit_number,
    entity = entity,
    surface_index = entity.surface.index,
    surface_name = entity.surface.name,
    position = {x = entity.position.x, y = entity.position.y},
    channel = channel_for(entity),
    role = Network.role(entity)
  }
end
function Network.init()
  storage.ipt = storage.ipt or {}
  storage.ipt.portals = storage.ipt.portals or {}
end
function Network.register(entity)
  if not (entity and entity.valid and Network.is_portal(entity) and entity.unit_number) then return false end
  apply_defaults(entity)
  entity.color = PortalColors[entity.name]
  entity.backer_name = name_for(entity)
  registry()[entity.unit_number] = record_for(entity)
  return true
end
function Network.unregister(entity)
  if entity and entity.unit_number and Network.is_portal(entity) then
    registry()[entity.unit_number] = nil
  end
end
function Network.refresh()
  local portals = registry()
  local seen = {}
  local renamed = {}
  for _, entity in pairs(game.train_manager.get_train_stops{type=NAMES}) do
    if entity.valid and entity.unit_number then
      apply_defaults(entity)
      entity.color = PortalColors[entity.name]
      local desired=name_for(entity)
      if entity.backer_name~=desired then
        renamed[entity.backer_name] = desired
        entity.backer_name=desired
      end
      portals[entity.unit_number] = record_for(entity)
      seen[entity.unit_number] = true
    end
  end
  if next(renamed) then
    -- The filter table is required, even when all trains should be returned.
    for _, train in pairs(game.train_manager.get_trains({})) do
      local schedule = train.schedule
      local changed = false
      if schedule and schedule.records then
        for _, order in ipairs(schedule.records) do
          if order.station and renamed[order.station] then
            order.station = renamed[order.station]
            changed = true
          end
        end
        if changed then train.schedule = schedule end
      end
    end
  end
  for unit_number in pairs(portals) do
    if not seen[unit_number] then portals[unit_number] = nil end
  end
end
function Network.get_destinations(source)
  if not (source and source.valid and Network.is_departure(source)) then return {} end
  local results={}
  for id,record in pairs(registry()) do
    local entity=record.entity
    if id~=source.unit_number and entity and entity.valid
      and Network.is_arrival(entity) and entity.surface.index~=source.surface.index
      and entity.force==source.force then
      results[#results+1]={unit_number=id, entity=entity, surface=entity.surface,
        surface_name=entity.surface.name, position=entity.position,channel=record.channel}
    end
  end
  table.sort(results,function(a,b)
    if a.surface_name==b.surface_name then return a.unit_number<b.unit_number end
    return a.surface_name<b.surface_name
  end)
  return results
end
function Network.count()
  local total=0
  for _,record in pairs(registry()) do
    if record.entity and record.entity.valid then total=total+1 end
  end
  return total
end
function Network.count_roles()
  local r={departure=0,arrival=0}
  for _,record in pairs(registry()) do
    if record.entity and record.entity.valid then
      local role=Network.role(record.entity)
      if role then r[role]=r[role]+1 end
    end
  end
  return r
end
function Network.channel_for(entity) return channel_for(entity) end
-- Only committed assignments advance the order. Route probes and retries are read-only.
function Network.mark_used(portal)
  local record = registry()[portal.unit_number]
  if record then
    storage.ipt.portal_sequence = (storage.ipt.portal_sequence or 0) + 1
    record.last_used = storage.ipt.portal_sequence
  end
end
function Network.can_path_to_stop(train, stop)
  if not (stop and stop.valid and stop.connected_rail and stop.connected_rail.valid) then return false end
  return game.train_manager.request_train_path{
    train=train, goals={{rail=stop.connected_rail, direction=stop.connected_rail_direction}},
    type="any-goal-accessible"
  }.found_path
end

function Network.select_portal(surface, target, force, role, train, include_full, excluded)
  local candidates = {}
  local schedule = train and train.schedule
  local order = schedule and schedule.records and schedule.records[schedule.current or 1]
  for _, record in pairs(registry()) do
    local portal = record.entity
    if portal and portal.valid and not (excluded and excluded[portal.unit_number]) and portal.surface.index == surface.index
      and portal.force == force and Network.role(portal) == role
      and portal.connected_rail and portal.connected_rail.valid
      and (Capacity.available(portal, train) or (include_full and portal.trains_limit > 0
        and not (portal.get_control_behavior() or {}).disabled)) then
      if train and (train.station == portal or (train.has_path and train.path_end_stop == portal)) then return portal end
      local dx, dy = portal.position.x - target.position.x, portal.position.y - target.position.y
      local priority = 0
      if include_full and not Capacity.available(portal, train) then priority = 2 end
      if not Power.ready(portal) then priority = priority + 1 end
      if order and order.station == portal.backer_name then priority = priority - 0.5 end
      candidates[#candidates+1] = {portal=portal, priority=priority, used=record.last_used or 0, distance=dx*dx+dy*dy}
    end
  end
  table.sort(candidates, function(a,b)
    if a.priority ~= b.priority then return a.priority < b.priority end
    if a.used ~= b.used then return a.used < b.used end
    if a.distance ~= b.distance then return a.distance < b.distance end
    return a.portal.unit_number < b.portal.unit_number
  end)
  for _, candidate in ipairs(candidates) do
    if not train or Network.can_path_to_stop(train, candidate.portal) then return candidate.portal end
  end
end
return Network
