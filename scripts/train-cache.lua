local Cache = {}
local Transport = require("scripts.transport")
local Power = require("scripts.portal-power")
local Network = require("scripts.network")
local Dispatch = require("scripts.dispatch")
local Logging = require("scripts.logging")
local Debug = require("scripts.debug")
local SURFACE = "ipt-train-cache"
local LIMIT = 32

local function lanes()
  storage.ipt.cache_lanes = storage.ipt.cache_lanes or {}
  return storage.ipt.cache_lanes
end

local function build_lane(index, force)
  local surface = game.get_surface(SURFACE)
  if not surface then
    surface = game.create_surface(SURFACE, {default_enable_all_autoplace_controls = false})
    surface.generate_with_lab_tiles = true
  end
  local y = index * 32
  for x = 0, 512, 32 do surface.request_to_generate_chunks({x, y}, 0) end
  surface.force_generate_chunk_requests()
  for x = 0, 510, 2 do
    if not surface.create_entity{name = "straight-rail", position = {x, y},
        direction = defines.direction.east, force = force} then return end
  end
  local stop = surface.create_entity{name = "train-stop", position = {14, y + 2},
    direction = defines.direction.east, force = force}
  if not (stop and stop.connected_rail) then return end
  stop.backer_name = "IPT Cache " .. index
  stop.trains_limit = 0
  return {stop = stop}
end

function Cache.store(train, source, transit, route)
  if not transit or not Power.ready(source) then return false end
  for _, carriage in ipairs(train.carriages) do
    if carriage.get_driver() then return false end
  end
  local slots = lanes()
  local lane
  for i = 1, LIMIT do
    local slot = slots[i]
    if slot and not slot.job and slot.stop and slot.stop.valid and slot.stop.force == source.force then
      lane = slot
      break
    elseif not slot then
      lane = build_lane(i, source.force)
      slots[i] = lane or {}
      break
    end
  end
  if not lane then return false end
  local id = train.id
  local moved, _, cached = Transport.transfer(train, lane.stop, source,
    route.schedule_index, nil, nil, nil, "in")
  if not moved then return false end
  Dispatch.detach(id)
  Network.mark_used(source)
  transit.source = lane.stop
  lane.job = {train = cached, transit = transit, lane = lane.stop}
  Debug.link(id, cached, SURFACE)
  Logging.file("info", "[IPT] Cached train " .. cached.id .. " for " .. route.station_name)
  return true
end

function Cache.jobs()
  local jobs = {}
  for _, lane in pairs(storage.ipt.cache_lanes or {}) do
    if lane.job and lane.job.train.valid and lane.job.lane.valid then jobs[#jobs + 1] = lane.job end
  end
  table.sort(jobs, function(a,b) return a.train.id < b.train.id end)
  return jobs
end

function Cache.release(job)
  for _, lane in pairs(lanes()) do
    if lane.job == job then
      lane.job = nil
      return
    end
  end
end

function Cache.count()
  local count = 0
  for _, lane in pairs(storage.ipt.cache_lanes or {}) do
    if lane.job then count = count + 1 end
  end
  return count
end

return Cache
