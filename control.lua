local Logging = require("scripts.logging")
local Capacity = require("scripts.portal-capacity")
local PortalWait = require("scripts.portal-wait")
local Power = require("scripts.portal-power")
local Effects = require("scripts.effects")
local Network = require("scripts.network")
local Transport = require("scripts.transport")
local Route = require("scripts.route")
local Display = require('scripts.display')
local Dispatch = require("scripts.dispatch")
local Debug = require("scripts.debug")
local Cache = require("scripts.train-cache")

script.on_nth_tick(12, function()
  Power.update_bars()
end)

local function message(event, text)
  local player = event.player_index and game.get_player(event.player_index)
  text=Display.icons_only(text)
  if player then player.print(text) else game.print(Display.icons_only(text)) end
end
local function register_entity(entity)
  if entity and entity.valid and Network.is_portal(entity) then Network.register(entity); Power.buffer(entity) end
end
local function unregister_entity(entity)
  if entity and Network.is_portal(entity) then Network.unregister(entity) end
end
local function init()
  local profiler = Logging.profile_start()
  Network.init()
  storage.ipt.viewed_portals = nil
  for _, player in pairs(game.players) do
    for _, parent in ipairs({player.gui.relative, player.gui.screen}) do
      local panel = parent.ipt_portal_charge
      if panel then panel.destroy() end
    end
  end
  Debug.init()
  Network.refresh()
  for _, entry in pairs(storage.ipt.portals) do Power.refresh(entry.entity) end
  storage.ipt.buffer_cost = Power.cost
  storage.ipt.locks = storage.ipt.locks or {}
  storage.ipt.cooldown = storage.ipt.cooldown or {}
  Dispatch.sync()
  Logging.profile_finish(profiler, "network initialization")
end
script.on_init(init)
script.on_configuration_changed(function()
  init()
  for _, job in pairs(storage.ipt.arrival_previews or {}) do
    if job.train.valid and storage.ipt.cooldown[job.train.id] == job.ready then
      storage.ipt.cooldown[job.train.id] = nil
    end
  end
  storage.ipt.arrival_previews = nil
end)
script.on_event({defines.events.on_built_entity, defines.events.on_robot_built_entity,
  defines.events.script_raised_built, defines.events.script_raised_revive}, function(e)
  register_entity(e.created_entity or e.entity)
end)
script.on_event({defines.events.on_pre_player_mined_item, defines.events.on_robot_pre_mined,
  defines.events.on_entity_died, defines.events.script_raised_destroy}, function(e) unregister_entity(e.entity) end)

script.on_event(defines.events.on_object_destroyed, function(e)
  if e.type == defines.target_type.entity then Power.remove(e.useful_id) end
end)
script.on_event(defines.events.on_entity_cloned, function(e)
  if e.destination.name == "ipt-portal-charge" or e.destination.name == "ipt-portal-charge-output" then e.destination.destroy()
  else register_entity(e.destination) end
end)

script.on_nth_tick(600, function()
  Logging.report_costs()
  Logging.prune_issues()
  Network.refresh()
  Dispatch.sync()
end)

commands.add_command("ipt-status", "Show Cybersyn 2 - Interplanetary Trains Plugin status.", function(e)
  Network.refresh()
  local status = Transport.status()
  message(e, "[IPT] Registered portals: " .. Network.count())
  message(e, "[IPT] Cached trains: " .. Cache.count())
  message(e, "[IPT] File logging level: " .. Logging.file_level())
  message(e, "[IPT] Routing: Cybersyn 2 deliveries and manually configured schedules")
  message(e, "[IPT] Cybersyn 2 portal topology: " .. tostring(storage.ipt.cs2_topology or "inactive"))
  message(e, "[IPT] Transfer: " .. status.backend .. " (" .. status.message .. ")")
end)

commands.add_command("ipt-test", "Check IPT portals and transfer readiness.", function(e)
  Network.refresh()
  local count = Network.count()
  local roles = Network.count_roles()
  local surfaces = {}
  for _, surface in pairs(game.surfaces) do
    if #surface.find_entities_filtered{name={'ipt-departure-portal','ipt-arrival-portal'}} > 0 then surfaces[#surfaces+1] = surface.name end
  end
  message(e, '[IPT TEST] Portals: '..count..' OUT='..roles.departure..' IN='..roles.arrival..'; surfaces: '..table.concat(surfaces, ', '))
  if #surfaces >= 2 then message(e, "[IPT TEST] PASS: multiple surfaces registered.")
  else message(e, "[IPT TEST] Need portal stops on at least two surfaces.") end
  message(e, "[IPT TEST] Transfers require matching, clear rail layouts at both portals.")
end)

-- The queue and tick budget live in save data so joining or reloading a game
-- cannot reset the budget for one multiplayer peer. No trial entities survive a yield.
local function queue_search(train, search, cached)
  local ipt=storage.ipt
  if not ipt.search_queue then ipt.search_queue={first=1,last=0,by_id={}} end
  local queue=ipt.search_queue
  if queue.by_id[train.id] then return end
  queue.last=queue.last+1
  queue[queue.last]={train=train,id=train.id,search=search,cache=cached}
  queue.by_id[train.id]=true
end

local function try_transfer(e)
  local train = e.train
  if not (train and train.valid) then return end
  local id = train.id
  local queue=storage.ipt.search_queue
  if queue and queue.by_id[id] then return end
  if storage.ipt.locks[id] or (storage.ipt.cooldown[id] and storage.ipt.cooldown[id] > game.tick) then return end
  local cached = e.cache
  if (train.manual_mode and not cached) or train.speed ~= 0 then return end
  local station = cached and cached.lane or train.station
  if not (station and station.valid and (cached or Network.is_departure(station))) then return end
  local transit = cached and cached.transit or Dispatch.transit(id)
  if transit and transit.started == game.tick then return end
  if not transit and Dispatch.managed(id) then return end
  storage.ipt.locks[id] = true
  if not cached then
    Debug.note(id,'ARRIVED-PORTAL',station.backer_name)
    Debug.observe(train,'portal arrival',station.backer_name)
  end
  local ok, err = pcall(function()
    if not transit then PortalWait.hold(train, station) end
    -- Leave later trains held for the next poll after an expensive failed search.
    if storage.ipt.last_failed_placement_tick == game.tick then return end
    local route, reason
    if transit then
      route, reason = Dispatch.resolve(station, transit)
    else
      route, reason = Route.resolve(train, station)
    end
    if not route then
      Logging.issue(id,train,"warning", "[IPT] Train " .. id .. " not routed: " .. tostring(reason))
      return
    end
    if route.waiting_for_pickup then
      if not cached and Cache.store(train, station, transit, route) then return end
      storage.ipt.cooldown[id] = game.tick + 60
      Debug.note(id, 'PORTAL-WAIT', 'reason=pickup-occupied station=' .. route.station_name .. ' retry_ticks=60')
      return
    end
    if route.waiting_for_capacity then
      if not cached and Cache.store(train, station, transit, route) then return end
      storage.ipt.cooldown[id] = game.tick + 60
      Debug.note(id, 'PORTAL-WAIT', 'reason=arrival-capacity target_surface=' .. route.target_surface.name .. ' retry_ticks=60')
      return
    end
    Debug.note(id,'ROUTE-SELECTED', 'source='..station.backer_name..' destination='..route.target_portal.backer_name
      ..' next='..tostring(route.station_name))
    local transferred, result, new_train, placement
    local search=e.search
    local target_id=route.target_stop and route.target_stop.unit_number
    if not search or not search.connected_exit or search.source~=station.unit_number or search.target~=target_id then
      search={source=station.unit_number,target=target_id,connected_exit=true,attempted={},lanes={}}
    end
    local attempted=search.attempted
    local excluded={}
    for lane_id in pairs(attempted) do excluded[lane_id]=true end
    if attempted[route.target_portal.unit_number] then
      route.target_portal=Network.select_portal(route.target_surface,route.target_stop,
        station.force,"arrival",nil,false,attempted)
    end
    result=search.failure or "Destination validation failed: no eligible arrival lane."
    local budget=storage.ipt.placement_budget
    if not budget or budget.tick~=game.tick then
      budget={tick=game.tick,remaining=4}
      storage.ipt.placement_budget=budget
    end
    local profiler = Logging.profile_start()
    while route.target_portal do
      local lane_id=route.target_portal.unit_number
      local lane=search.lanes[lane_id] or {checked=0}
      search.lanes[lane_id]=lane
      transferred, result, new_train, placement = Transport.transfer(train, route.target_portal,
        station, route.schedule_index, route.target_stop, lane, budget, cached and "out" or nil)
      if result=="source-power" or result=="arrival-power" then
        excluded[lane_id]=true
        local alternate
        if result=="arrival-power" then
          alternate=Network.select_portal(route.target_surface,route.target_stop,station.force,"arrival",nil,false,excluded)
        end
        if not alternate then
          if not cached and result == "arrival-power" and Cache.store(train, station, transit, route) then return end
          if not transit then PortalWait.hold(train, station) end
          storage.ipt.cooldown[id]=game.tick+60
          Debug.note(id,'PORTAL-WAIT','reason='..result..' destination='..route.target_portal.backer_name..' retry_ticks=60')
          return
        end
        route.target_portal=alternate
      elseif result=="pending" then
        if not transit then PortalWait.hold(train, station) end
        queue_search(train,search,cached)
        return
      else
        if transferred or not train.valid then break end
        -- A free limit slot does not guarantee physically clear track (for example,
        -- a manually parked train). Try the next portal only after a rolled-back placement.
        if not result:find("Destination validation failed", 1, true) then break end
        search.failure=result
        attempted[route.target_portal.unit_number] = true
        excluded[lane_id]=true
        local alternate = Network.select_portal(route.target_surface, route.target_stop,
          station.force, "arrival", nil, false, excluded)
        if not alternate then break end
        route.target_portal = alternate
      end
    end
    Logging.profile_finish(profiler, "transfer train="..id.." attempts="..tostring(placement and placement.attempts or result))
    if transferred then
      if cached then Cache.release(cached) end
      Logging.clear_issue(id)
      Network.mark_used(route.target_portal)
      -- On success, play a short effect at the departure and arrival portals.
      -- Errors in optional feedback must never interrupt a completed transfer.
      if not cached then pcall(Effects.trigger, station, placement.departure_surge) end
      if new_train and new_train.valid then
        pcall(Effects.arrival, route.target_portal, new_train)
        Debug.link(id,new_train,route.target_surface.name)
        if placement then
          Debug.note(new_train.id,'PLACEMENT',string.format('offset=(%.2f,%.2f) attempts=%d',
            placement.dx,placement.dy,placement.attempts))
        end
        storage.ipt.cooldown[new_train.id] = game.tick + 180
        local cleaned,repaired,why
        if transit then
          cleaned,repaired,why=pcall(Dispatch.finish,id,new_train,transit)
        else
          cleaned,repaired=pcall(function() new_train.manual_mode=false; return true end)
        end
        Debug.note(new_train.id,'POST-TRANSFER-REPAIR', 'ok='..tostring(cleaned and repaired)..' result='..tostring(why or repaired))
        Debug.observe(new_train,'post-transfer',tostring(why or repaired))
        if not cleaned or not repaired then
          new_train.manual_mode=true
          Debug.note(new_train.id,'REPAIR-FAILED',tostring(why or repaired))
          Logging.chat("error", '[IPT] Train '..new_train.id..' transferred but schedule repair failed; train held in manual: '..tostring(why or repaired))
        end
      end
      Logging.chat("info", "[IPT] Train " .. id .. " -> " .. (new_train and new_train.id or '?') .. " transferred " .. station.surface.name .. " -> " .. route.target_surface.name
        .. " for '" .. route.station_name .. "'.")
    else
      if train.valid and not cached and result:find("Destination validation failed", 1, true)
          and Cache.store(train, station, transit, route) then return end
      if train.valid and not transit then PortalWait.hold(train, station) end
      -- Do not flood multiplayer chat or repeatedly clone candidate rolling
      -- stock if a portal's arrival rail geometry remains unsuitable.
      if result:find("Destination validation failed", 1, true) then
        storage.ipt.last_failed_placement_tick = game.tick
      end
      storage.ipt.cooldown[id] = game.tick + 300
      Logging.issue(id,train,"error", "[IPT] Train " .. id .. " not transferred: " .. result)
    end
  end)
  storage.ipt.locks[id] = nil
  if not ok then
    Debug.note(id,'TRANSFER-FAILED',tostring(err))
    Logging.chat("error", "[IPT] Transfer error for train " .. id .. ": " .. tostring(err))
  end
end
script.on_event(defines.events.on_train_changed_state, try_transfer)
script.on_nth_tick(1,function(event)
  Effects.update(event.tick)
  Dispatch.release_arrivals()
  local queue=storage.ipt.search_queue
  if not queue then return end
  local job=queue[queue.first]
  queue[queue.first]=nil
  queue.by_id[job.id]=nil
  queue.first=queue.first+1
  if queue.first>queue.last then storage.ipt.search_queue=nil end
  if job.train.valid then try_transfer({train=job.train,search=job.search,cache=job.cache}) end
end)

-- Retry stationary trains even when no new train-state event is emitted.
script.on_nth_tick(30, function()
  Capacity.ensure_fresh()
  Dispatch.check_pending()
  for _, cached in ipairs(Cache.jobs()) do try_transfer({train=cached.train, cache=cached}) end
  PortalWait.refresh()
  local waiting = {}
  for _, record in pairs(storage.ipt.portals or {}) do
    local portal = record.entity
    if portal and portal.valid and Network.is_departure(portal) then
      local train = portal.get_stopped_train()
      if train and train.valid and not train.manual_mode then waiting[#waiting + 1] = train end
    end
  end
  table.sort(waiting, function(a, b) return a.id < b.id end)
  for _, train in ipairs(waiting) do try_transfer({train=train}) end
end)
