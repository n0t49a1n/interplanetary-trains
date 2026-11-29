-- Cross-surface rolling-stock clone-and-swap backend.
-- All operations run in deterministic Factorio simulation, never on a client.
-- Searches for whole-train placement on the arrival track instead of assuming
-- departure and arrival stops are offset identically along the rails.
local Effects = require("scripts.effects")
local PortalWait = require("scripts.portal-wait")
local Power = require("scripts.portal-power")
local Transport = {}
local Capacity = require("scripts.portal-capacity")
local Cybersyn = require("scripts.cybersyn")
local Network = require('scripts.network')

-- Factorio control stage does not provide table.deepcopy (a data-stage helper).
-- Train schedules are plain Lua tables; recursively copy them without sharing
-- nested records or wait conditions with the source schedule.
local function copy_schedule_value(value, seen)
  if type(value) ~= "table" then return value end
  seen = seen or {}
  if seen[value] then return seen[value] end
  local result = {}
  seen[value] = result
  for k, v in pairs(value) do
    result[copy_schedule_value(k, seen)] = copy_schedule_value(v, seen)
  end
  return result
end

local function log_reason(reason)
  return reason or "unknown transfer failure"
end

local stock_types = {"locomotive","cargo-wagon","fluid-wagon","artillery-wagon"}
local max_reach
local function coupler_reach(prototype)
  return (prototype.joint_distance + prototype.connection_distance) / 2
end

local function straight_exit_length(origin, x, y, limit)
  local rail, direction = origin, nil
  local length = 0
  while length < limit do
    local next_rail, back
    for _, end_direction in ipairs({defines.rail_direction.front, defines.rail_direction.back}) do
      if end_direction ~= direction then
        local candidate, candidate_back = rail.get_connected_rail{
          rail_direction=end_direction, rail_connection_direction=defines.rail_connection_direction.straight}
        if candidate and candidate.valid then
          local dx, dy = candidate.position.x-rail.position.x, candidate.position.y-rail.position.y
          if dx*x+dy*y > 0 and math.abs(dx*y-dy*x) < 0.01
            and (candidate.type=="straight-rail" or candidate.type=="legacy-straight-rail"
              or candidate.type=="elevated-straight-rail") then
            next_rail, back = candidate, candidate_back
            break
          end
        end
      end
    end
    if not next_rail then break end
    rail, direction = next_rail, back
    length = (rail.position.x-origin.position.x)*x + (rail.position.y-origin.position.y)*y
  end
  return length
end

local function longest_reach()
  if not max_reach then
    max_reach = 0
    for _, kind in ipairs(stock_types) do
      for _, prototype in pairs(prototypes.get_entity_filtered{{filter="type",type=kind}}) do
        max_reach = math.max(max_reach, coupler_reach(prototype))
      end
    end
  end
  return max_reach
end

-- A clone can couple to an existing train before clone() even returns.
-- Check the complete candidate footprint before creating any rolling stock.
local function lane_occupied(surface, footprint, dx, dy)
  -- On curves the engine may snap a clone several tiles sideways and rotate
  -- it before clone() returns. Include that displacement in every direction.
  local snap_margin = 6
  local margin = 2 * longest_reach() + snap_margin
  local nearby = surface.find_entities_filtered{type=stock_types, area={
    {footprint.left+dx-margin,footprint.top+dy-margin},
    {footprint.right+dx+margin,footprint.bottom+dy+margin}}}
  for _, other in ipairs(nearby) do
    local pos = other.position
    local reach = coupler_reach(other.prototype)
    for _, car in ipairs(footprint) do
      local x, y = pos.x - (car.x+dx), pos.y - (car.y+dy)
      local clearance = car.reach + reach + snap_margin
      if x*x + y*y <= clearance*clearance then
        -- Parallel platforms can still accept trains side by side on straight
        -- track. Only grant that exception when there is no bend or crossing
        -- near the requested position for the clone to snap onto.
        local parallel = math.abs((other.orientation-car.orientation+0.25)%0.5-0.25) < 0.00001
        if not parallel or math.abs(x*car.ay-y*car.ax) < 3 then return true end
        local rails = surface.find_entities_filtered{position={car.x+dx,car.y+dy}, radius=snap_margin,
          type={"straight-rail","legacy-straight-rail","curved-rail-a","curved-rail-b","legacy-curved-rail",
            "half-diagonal-rail","rail-ramp","elevated-straight-rail","elevated-half-diagonal-rail",
            "elevated-curved-rail-a","elevated-curved-rail-b"}}
        if #rails == 0 then return true end
        for _, rail in ipairs(rails) do
          if (rail.type ~= "straight-rail" and rail.type ~= "legacy-straight-rail" and rail.type ~= "elevated-straight-rail")
            or math.abs((rail.direction/16-car.orientation+0.25)%0.5-0.25) > 0.00001 then return true end
        end
      end
    end
  end
  return false
end

local function dispose(clones)
  for i = #clones, 1, -1 do
    local e = clones[i]
    if e and e.valid then pcall(function() e.destroy{raise_destroy = false} end) end
  end
end

local Riders = require("scripts.riders")
local riders_of = Riders.collect
local restore_riders = Riders.restore
local transfer_riders = Riders.transfer

local function same_contents(a,b)
  -- LuaEntity has get_inventory(), not get_contents(). Compare supported
  -- rolling stock inventories including item quality and stack totals.
  local names = {"cargo_wagon", "fuel", "burnt_result", "artillery_wagon_ammo"}
  for _, name in ipairs(names) do
    local slot = defines.inventory[name]
    if slot then
      local oka, ia = pcall(function() return a.get_inventory(slot) end)
      local okb, ib = pcall(function() return b.get_inventory(slot) end)
      if oka and okb and ia and ib then
        local function keyed(inv)
          local t = {}
          for _, entry in pairs(inv.get_contents()) do
            local quality = entry.quality
            if type(quality) == "table" then quality = quality.name end
            local k = entry.name .. "/" .. tostring(quality or "normal")
            t[k] = (t[k] or 0) + entry.count
          end
          return t
        end
        local x,y=keyed(ia),keyed(ib)
        for k,v in pairs(x) do if y[k] ~= v then return false end end
        for k,v in pairs(y) do if x[k] ~= v then return false end end
      end
    end
  end
  return true
end

local function same_fluids(a,b)
  local x,y = a.get_fluid_contents(), b.get_fluid_contents()
  for k,v in pairs(x) do if math.abs(v-(y[k] or 0)) > 0.01 then return false end end
  for k,v in pairs(y) do if math.abs(v-(x[k] or 0)) > 0.01 then return false end end
  return true
end

function Transport.status()
  return {backend = "guarded-clone", enabled = true,
    message = "Checks free destination track for the whole train; seated characters travel with their carriages."}
end

function Transport.can_transfer(train, destination, source)
  if not (train and train.valid) then return false, "Invalid train." end
  if not (source and source.valid and Network.is_departure(source)) then return false, "Invalid source IPT portal." end
  if not (destination and destination.valid and Network.is_arrival(destination)) then return false, "Invalid destination IPT portal." end
  if source.surface.index == destination.surface.index then return false, "Portals are on the same surface." end
  if train.station ~= source then return false, "Train must be stopped at the source portal." end
  if train.speed ~= 0 then return false, "Train is still moving." end
  if train.manual_mode then return false, "Train is in manual mode." end
  if #train.carriages == 0 then return false, "Empty train." end
  if not Capacity.available(destination) then return false, "Arrival portal has no free train-limit slots." end
  return true
end

function Transport.transfer(train, destination, source, schedule_index, target_stop, search, budget)
  local ok, reason = Transport.can_transfer(train, destination, source)
  if not ok then return false, log_reason(reason) end
  local departure_charge = Power.buffer(source)
  if departure_charge.energy < Power.cost then return false, "source-power" end
  local arrival_charge = Power.buffer(destination)
  if arrival_charge.energy < Power.cost then return false, "arrival-power" end
  local originals = {}
  for i, carriage in ipairs(train.carriages) do originals[i] = carriage end
  local riders, rider_error = riders_of(originals)
  if not riders then return false, rider_error end
  local schedule = train.schedule
  if not (schedule and schedule.records and schedule.records[schedule_index]) then
    return false, "Train schedule changed; transfer cancelled."
  end

  -- Portal stops are NOT required to be placed at identical positions along
  -- their tracks. v0.5.12 used only destination.position-source.position,
  -- which can put carriage 1 between rails even when a long clear track exists.
  --
  -- Anchor by the *connected rails*, then deterministically search for a free
  -- rotation and translation along the arrival track. All carriages must clone, preserve
  -- contents and couple into EXACTLY one new train, or the attempt is undone.
  -- The originals are never touched until the entire destination is valid.
  local source_rail = source.connected_rail
  local destination_rail = destination.connected_rail
  if not (destination_rail and destination_rail.valid) then
    return false, "Arrival portal has no connected rail. Connect an arrival track."
  end
  if not (source_rail and source_rail.valid) then
    return false, "Departure portal has no connected rail. Connect its track."
  end
  local target = destination.surface
  local clones = {}
  local attempts = 0
  local placement = nil
  local first_failure = nil
  local last_failure = nil
  local unreachable_positions = 0

  local turn = ((destination.direction - source.direction) / (defines.direction.east * 4)) % 1
  local angle = turn * 2 * math.pi
  local cosine, sine = math.cos(angle), math.sin(angle)
  local function rotate(x, y)
    return x*cosine-y*sine, x*sine+y*cosine
  end

  -- Carriage-to-carriage alignment also supports double-ended locomotives;
  -- for a single-carriage train use its actual facing orientation.
  local along_x, along_y
  if #originals >= 2 then
    along_x = originals[2].position.x - originals[1].position.x
    along_y = originals[2].position.y - originals[1].position.y
    local length = math.sqrt(along_x*along_x + along_y*along_y)
    if length > 0.01 then
      along_x, along_y = along_x/length, along_y/length
    end
  end
  if not along_x then
    local angle = (originals[1].orientation or 0) * 2 * math.pi
    along_x, along_y = math.sin(angle), -math.cos(angle)
  end

  along_x, along_y = rotate(along_x, along_y)
  local exit_angle = destination.direction * 2 * math.pi / (defines.direction.east * 4)
  local exit_x, exit_y = math.sin(exit_angle), -math.cos(exit_angle)
  local exit_alignment = along_x*exit_x + along_y*exit_y
  if exit_alignment < 0 then
    along_x, along_y, exit_alignment = -along_x, -along_y, -exit_alignment
  end
  if exit_alignment < 0.01 then
    along_x, along_y, exit_alignment = exit_x, exit_y, 1
  end

  local footprint = {left=math.huge,top=math.huge,right=-math.huge,bottom=-math.huge}
  local rear, front = math.huge, -math.huge
  for _, carriage in ipairs(originals) do
    local x,y = rotate(carriage.position.x,carriage.position.y)
    local angle = (carriage.orientation + turn) * 2 * math.pi
    local ax,ay = math.sin(angle),-math.cos(angle)
    local reach = coupler_reach(carriage.prototype)
    rear = math.min(rear, x*exit_x+y*exit_y-math.abs(ax*exit_x+ay*exit_y)*reach)
    front = math.max(front, x*exit_x+y*exit_y+math.abs(ax*exit_x+ay*exit_y)*reach)
    footprint[#footprint+1] = {x=x,y=y,ax=ax,ay=ay,reach=reach,orientation=carriage.orientation+turn}
    footprint.left = math.min(footprint.left,x-math.abs(ax)*reach)
    footprint.right = math.max(footprint.right,x+math.abs(ax)*reach)
    footprint.top = math.min(footprint.top,y-math.abs(ay)*reach)
    footprint.bottom = math.max(footprint.bottom,y+math.abs(ay)*reach)
  end
  local rail_position = destination_rail.position
  local lane_end = straight_exit_length(destination_rail, exit_x, exit_y, front-rear+52)
  if lane_end+1 < front-rear then
    return false, "Destination validation failed: not enough continuous straight track from the arrival portal."
  end

  local function try_position(dx, dy)
    attempts = attempts + 1
    local end_position=front+(dx-rail_position.x)*exit_x+(dy-rail_position.y)*exit_y
    if end_position > lane_end+1.001 then
      last_failure = "Train would extend beyond the portal's connected straight track."
      return false
    end
    for _, car in ipairs(footprint) do
      local x,y=car.x+dx-rail_position.x,car.y+dy-rail_position.y
      if math.abs(x*exit_y-y*exit_x)>0.15 then
        last_failure = "Landing position is off the portal's connected track."
        return false
      end
    end
    if lane_occupied(target,footprint,dx,dy) then
      last_failure = "Arrival track occupied within coupling distance."
      first_failure = first_failure or last_failure
      return false
    end
    local attempted = {}
    local ok, err = pcall(function()
      for i, carriage in ipairs(originals) do
        local x, y = rotate(carriage.position.x, carriage.position.y)
        local position = {x=x + dx, y=y + dy}
        local copy = carriage.clone{position=position, surface=target, force=carriage.force,
                                    create_build_effect_smoke=false}
        if not (copy and copy.valid) then
          error("No matching free rails for carriage " .. i)
        end
        attempted[#attempted + 1] = copy
        local expected_orientation = (carriage.orientation + turn) % 1
        local function orientation_error()
          return math.abs((copy.orientation-expected_orientation+0.5)%1-0.5)
        end
        -- Cloning aligns to rails, but can choose the opposite facing direction.
        if copy.type == "locomotive" and orientation_error() > 0.001 then
          copy.disconnect_rolling_stock(defines.rail_direction.front)
          copy.disconnect_rolling_stock(defines.rail_direction.back)
          copy.rotate{reverse=false}
          copy.connect_rolling_stock(defines.rail_direction.front)
          copy.connect_rolling_stock(defines.rail_direction.back)
        end
        local facing_error = orientation_error()
        -- Wagons are bidirectional and cannot be flipped with the locomotive rotate API.
        local aligned = facing_error < 0.001 or (copy.type ~= "locomotive" and math.abs(facing_error-0.5) < 0.001)
        if not aligned then error("Arrival rail cannot match carriage orientation " .. i) end
        if copy.name ~= carriage.name or copy.surface.index ~= target.index
            or math.abs(copy.position.x-position.x) > 0.15
            or math.abs(copy.position.y-position.y) > 0.15 then
          error("Cloned carriage moved or changed type at carriage " .. i)
        end
        if not same_contents(carriage,copy) or not same_fluids(carriage,copy) then
          error("Cargo/fluid mismatch in carriage " .. i)
        end
      end
      local joined = attempted[1].train
      if not (joined and joined.valid and #joined.carriages == #originals) then
        error("Destination carriages are not coupled into one complete train")
      end
      local seen = {}
      for _, carriage in ipairs(joined.carriages) do seen[carriage.unit_number] = true end
      for _, carriage in ipairs(attempted) do
        if carriage.train ~= joined or not seen[carriage.unit_number] then
          error("Destination carriage is uncoupled or joined to a different train")
        end
      end
      if target_stop and not Network.can_path_to_stop(joined, target_stop) then
        unreachable_positions = unreachable_positions + 1
        error("No onward path from this landing position")
      end
    end)
    if not ok then
      dispose(attempted)
      if not first_failure then first_failure = tostring(err) end
      last_failure = tostring(err)
      return false
    end
    clones = attempted
    placement = {dx=clones[1].position.x-originals[1].position.x,
                 dy=clones[1].position.y-originals[1].position.y, attempts=attempts, rotation=turn}
    return true
  end

  -- Rotate offsets around connected rails first, with the stop positions as fallback.
  local function anchor(from, to)
    local x,y=rotate(from.x,from.y)
    local dx,dy=to.x-x,to.y-y
    local rail=destination_rail.position
    local clearance=rear+(dx-rail.x)*exit_x+(dy-rail.y)*exit_y
    -- Shift the complete footprint beyond the portal, retaining straight-rail alignment.
    local shift=2*math.max(0,math.ceil(-clearance/(2*exit_alignment)))
    return {dx=dx+along_x*shift,dy=dy+along_y*shift}
  end
  local anchors = {
    anchor(source_rail.position,destination_rail.position),
    anchor(source.position,destination.position)
  }
  -- Search forward at two-tile spacings first, then check odd offsets.
  local distances={0}
  for distance=2,48,2 do
    distances[#distances+1]=distance
  end
  for distance=1,47,2 do
    distances[#distances+1]=distance
  end
  local visited={}
  local position_index=0
  for _,anchor in ipairs(anchors) do
    if placement then break end
    for _,distance in ipairs(distances) do
      local dx=anchor.dx+along_x*distance
      local dy=anchor.dy+along_y*distance
      -- Avoid duplicate work across the two anchors (the same rail location
      -- is sometimes described by both connected rail and stop positions).
      local key=string.format('%.3f/%.3f',dx,dy)
      if not visited[key] then
        visited[key]=true
        position_index=position_index+1
        if not search or position_index > search.checked then
          if budget then
            if budget.remaining == 0 then return false, "pending" end
            budget.remaining = budget.remaining - 1
          end
          if try_position(dx,dy) then break end
          if search then
            search.checked=position_index
            search.unreachable=(search.unreachable or 0)+unreachable_positions
            unreachable_positions=0
            search.first_failure=search.first_failure or first_failure
          end
        end
      end
    end
  end
  if not placement then
    if search then
      attempts=search.checked
      unreachable_positions=search.unreachable or 0
      first_failure=search.first_failure
    end
    local lane = destination.backer_name .. " on " .. target.name
    if unreachable_positions > 0 then
      return false, "Destination validation failed: "..lane.." fits the train at "..unreachable_positions
        .." positions, but it cannot path to "..target_stop.backer_name.." from any of them."
    end
    return false, "Destination validation failed after "..attempts..
      " aligned positions at "..lane..": no clear connected rails for the whole train. "..
      "Check arrival track direction, rail alignment and train clearance. "..
      "First error: "..tostring(first_failure or "unknown")..
      "; last error: "..tostring(last_failure or "unknown")
  end

  -- Prepare the permanent Cybersyn train-ID transfer bridge.
  local bridge, bridge_error = Cybersyn.prepare(train.id)
  if not bridge then
    dispose(clones)
    return false, bridge_error
  end

  -- Rider move is reversible while the original train still exists.
  local moved, move_error = transfer_riders(riders, clones)
  if not moved then
    restore_riders(riders)
    dispose(clones)
    return false, "Player transfer failed; source train retained: " .. move_error
  end

  local created_train = clones[1].train
  local schedule_ok, schedule_error = pcall(function()
    created_train.manual_mode = true
    local next_schedule = copy_schedule_value(schedule)
    PortalWait.restore_copy(train, next_schedule)
    next_schedule.current = schedule_index
    created_train.schedule = next_schedule
  end)
  if not schedule_ok then
    restore_riders(riders)
    dispose(clones)
    return false, "Could not assign schedule; source retained: " .. tostring(schedule_error)
  end

  -- Guard Cybersyn's ID before destroying rolling stock. If we cannot guard it,
  -- roll back without touching the source train.
  local guarded, guard_error = Cybersyn.start(bridge)
  if not guarded then
    restore_riders(riders)
    dispose(clones)
    return false, "Cybersyn guard failed; source retained: " .. tostring(guard_error)
  end

  placement.departure_surge = Effects.capture(originals)
  departure_charge.energy = departure_charge.energy - Power.cost
  arrival_charge.energy = arrival_charge.energy - Power.cost
  Capacity.reserve_arrival(destination, created_train)

  -- Commit: destructive step only after destination exists and players are seated.
  -- Note: mod integrations tracking old train/entity IDs must re-discover the new train.
  for _, carriage in ipairs(originals) do
    if carriage.valid then carriage.destroy{raise_destroy = true} end
  end
  if created_train and created_train.valid then
    local migrated, migration_error = Cybersyn.finish(bridge, created_train)
    if not migrated then
      -- Source has already been removed; preserve the destination train and halt
      -- automation rather than run a delivery Cybersyn cannot safely track.
      created_train.manual_mode = true
      return false, "Train moved but Cybersyn state needs repair; destination train "
        .. created_train.id .. " left in MANUAL mode: " .. tostring(migration_error)
    end
    -- Keep destination train in MANUAL until control.lua has restored
    -- its precise Cybersyn target. Enabling auto here lets Factorio skip
    -- the provider (L) before the destination-stage repair can run.
    return true, "Transferred to " .. target.name, created_train, placement
  end
  return false, "Original removed but destination train was invalidated by another mod."
end

return Transport
