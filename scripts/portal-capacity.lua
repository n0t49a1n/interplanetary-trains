local Capacity = {}
local last_cleanup_tick

local function reservations()
  storage.ipt = storage.ipt or {}
  storage.ipt.arrival_reservations = storage.ipt.arrival_reservations or {}
  return storage.ipt.arrival_reservations
end

local function overlaps(a, b)
  return a.left_top.x <= b.right_bottom.x and a.right_bottom.x >= b.left_top.x
    and a.left_top.y <= b.right_bottom.y and a.right_bottom.y >= b.left_top.y
end

-- Keep a slot until every arriving carriage clears its original arrival area.
-- Store entities rather than a train ID so coupling/uncoupling cannot leak slots.
function Capacity.refresh()
  last_cleanup_tick = game.tick
  local held = reservations()
  for key, reservation in pairs(held) do
    local portal = reservation.portal
    local occupied = false
    if portal.valid then
      for _, carriage in ipairs(reservation.carriages) do
        if carriage.valid and carriage.surface.index == portal.surface.index
          and overlaps(carriage.bounding_box, reservation.area) then
          occupied = true
          break
        end
      end
    end
    if not occupied then
      if portal.valid then
        portal.script_reservations_count = math.max(0, portal.script_reservations_count - 1)
      end
      held[key] = nil
    end
  end
end

-- Shared by the periodic loop and event/direct-call validation paths.
function Capacity.ensure_fresh()
  if last_cleanup_tick ~= game.tick then Capacity.refresh() end
end

function Capacity.available(portal, train)
  Capacity.ensure_fresh()
  if not (portal and portal.valid and portal.connected_rail and portal.connected_rail.valid) then return false end
  -- A train already at an OUT stop may leave even if its limit has since dropped.
  if train and train.valid and train.station == portal then return true end
  local control = portal.get_control_behavior()
  if control and control.disabled then return false end
  local limit = portal.trains_limit
  if limit == 0 then return false end
  local count = portal.trains_count
  -- Do not evict an approaching train merely because its own reservation fills the stop.
  if train and train.valid and train.path_end_stop == portal then count = math.max(0, count - 1) end
  return count < limit
end

function Capacity.reserve_arrival(portal, train)
  local held = reservations()
  if held[train.id] then return end
  local carriages, area = {}, nil
  for _, carriage in ipairs(train.carriages) do
    carriages[#carriages + 1] = carriage
    local box = carriage.bounding_box
    if not area then
      area = {left_top = {x=box.left_top.x, y=box.left_top.y},
        right_bottom = {x=box.right_bottom.x, y=box.right_bottom.y}}
    else
      area.left_top.x = math.min(area.left_top.x, box.left_top.x)
      area.left_top.y = math.min(area.left_top.y, box.left_top.y)
      area.right_bottom.x = math.max(area.right_bottom.x, box.right_bottom.x)
      area.right_bottom.y = math.max(area.right_bottom.y, box.right_bottom.y)
    end
  end
  if not area then return end
  portal.script_reservations_count = portal.script_reservations_count + 1
  held[train.id] = {portal=portal, carriages=carriages, area=area}
end

return Capacity
