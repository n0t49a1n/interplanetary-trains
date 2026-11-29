local Recovery = require("scripts.orphan-recovery")
local Maintenance = require("scripts.maintenance")
local Logging = require("scripts.logging")
local Capacity = require("scripts.portal-capacity")
local PortalWait = require("scripts.portal-wait")
local Power = require("scripts.portal-power")
local Effects = require("scripts.effects")
local Network = require("scripts.network")
local Transport = require("scripts.transport")
local Route = require("scripts.route")
local Display = require('scripts.display')
local Cybersyn = require("scripts.cybersyn")
local Dispatch = require("scripts.dispatch")
local Debug = require("scripts.debug")

script.on_nth_tick(12, function()
  Recovery.check()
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
  if Dispatch.present() then Dispatch.sync() end
  Logging.profile_finish(profiler, "network initialization")
end
-- Cybersyn custom event IDs must be obtained during a Factorio lifecycle event,
-- never at control.lua top level (remote.call is forbidden there).
local function subscribe_cybersyn()
  if remote.interfaces.cybersyn and remote.interfaces.cybersyn.get_on_train_removed then
    script.on_event(remote.call("cybersyn","get_on_train_removed"),Recovery.removed)
  end
  if Dispatch.present() and remote.interfaces.cybersyn.get_on_train_status_changed then
    local ok, event_id = pcall(remote.call, 'cybersyn', 'get_on_train_status_changed')
    if ok and type(event_id) == 'number' then
      script.on_event(event_id, Dispatch.on_status)
    elseif not ok then
      Logging.file("error", '[IPT] Could not subscribe to Cybersyn status: ' .. tostring(event_id))
    end
  end
end
script.on_init(function()
  subscribe_cybersyn()
  init()
end)
script.on_configuration_changed(function()
  subscribe_cybersyn()
  init()
  -- Release source trains held by arrival animations in older saves.
  for _, job in pairs(storage.ipt.arrival_previews or {}) do
    if job.train.valid and storage.ipt.cooldown[job.train.id]==job.ready then
      storage.ipt.cooldown[job.train.id]=nil
    end
  end
  storage.ipt.arrival_previews=nil
end)
-- on_load may register handlers, but must not read/write persistent storage.
script.on_load(subscribe_cybersyn)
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

-- Status events still repair immediately; periodic reconciliation is spread over a second.
script.on_nth_tick(10, function()
  if not Dispatch.present() then return end
  local profiler = Logging.profile_start()
  if game.tick % 60 == 0 then
    local ok, tracked = pcall(remote.call, 'cybersyn', 'read_global', 'trains')
    Maintenance.start(ok and type(tracked)=='table' and tracked or {})
  end
  local processed = Maintenance.step(function(id, train)
    local routed,success,why=pcall(Dispatch.repair_stage,train)
    if routed and why==Dispatch.skipped then return end
    if not routed then
      Logging.file("error", '[IPT] Cybersyn route reconcile error: '..tostring(success))
      Debug.note(id,'REPAIR-FAILED',tostring(success))
    elseif not success then
      Debug.note(id,'REPAIR-FAILED',tostring(why))
    end
    Debug.observe(train, 'reconcile', (routed and tostring(why) or tostring(success)))
  end)
  Logging.profile_finish(profiler, 'repair batch trains='..processed)
end)

script.on_nth_tick(600, function()
  Logging.report_costs()
  Logging.prune_issues()
  for id, record in pairs(storage.ipt.routed_entities or {}) do
    if not record.entity.valid then storage.ipt.routed_entities[id]=nil end
  end
  Network.refresh()
  if Dispatch.present() then
    local profiler = Logging.profile_start()
    local ok,err=pcall(Dispatch.sync)
    Logging.profile_finish(profiler, "surface sync links="..tostring(storage.ipt.cybersyn_links))
    if not ok then Logging.file("error", '[IPT] Cybersyn connection sync failed: '..tostring(err)) end
  end
end)


commands.add_command("ipt-recover", "Return empty manual trains with abandoned portal deliveries to reachable Cybersyn depots.", function(e)
  local player = e.player_index and game.get_player(e.player_index)
  local count = 0
  for _, train in pairs(game.train_manager.get_trains(player and {force=player.force} or {})) do
    if Recovery.try(train) then count = count + 1 end
  end
  message(e,"[IPT] Returned "..count.." empty stranded portal train(s) to depot.")
end)

commands.add_command("ipt-status", "Show Interplanetery Trains status.", function(e)
  Network.refresh()
  local status = Transport.status()
  message(e, "[IPT] Registered portals: " .. Network.count())
  message(e, "[IPT] File logging level: " .. Logging.file_level())
  message(e, "[IPT] Routing: Cybersyn automatic dispatch + normal scheduled trains")
  message(e, "[IPT] Cybersyn portal connections: "..(storage.ipt.cybersyn_links or 0).."; dispatched routes patched: "..(storage.ipt.cybersyn_routed or 0))
  message(e, "[IPT] Cybersyn: " .. (Cybersyn.present() and "detected" or "not installed")
    .. "; train-ID transfer always enabled")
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
  message(e, "[IPT TEST] Cybersyn connected surface pairs: "..(storage.ipt.cybersyn_links or 0))
  message(e, "[IPT TEST] Transfers require matching, clear rail layouts at both portals.")
end)

-- The queue and tick budget live in save data so joining or reloading a game
-- cannot reset the budget for one multiplayer peer. No trial entities survive a yield.
local function queue_search(train, search)
  local ipt=storage.ipt
  if not ipt.search_queue then ipt.search_queue={first=1,last=0,by_id={}} end
  local queue=ipt.search_queue
  if queue.by_id[train.id] then return end
  queue.last=queue.last+1
  queue[queue.last]={train=train,id=train.id,search=search}
  queue.by_id[train.id]=true
end

local function try_transfer(e)
  local train = e.train
  if not (train and train.valid) then return end
  local id = train.id
  local queue=storage.ipt.search_queue
  if queue and queue.by_id[id] then return end
  if storage.ipt.locks[id] or (storage.ipt.cooldown[id] and storage.ipt.cooldown[id] > game.tick) then return end
  if train.manual_mode or train.speed ~= 0 then return end
  local station = train.station
  if not (station and station.valid and Network.is_departure(station)) then return end
  if Dispatch.local_delivery(id) then return end
  storage.ipt.locks[id] = true
  Debug.note(id,'ARRIVED-PORTAL',station.backer_name)
  Debug.observe(train,'portal arrival',station.backer_name)
  local ok, err = pcall(function()
    PortalWait.hold(train, station)
    -- Leave later trains held for the next poll after an expensive failed search.
    if storage.ipt.last_failed_placement_tick == game.tick then return end
    local route = Dispatch.resolve_at_portal(train,station)
    local reason
    if not route and Cybersyn.managed(id) then
      local cy_details=Dispatch.describe(id)
      Debug.note(id,'ROUTE-UNREADY','Cybersyn managed but resolve_at_portal returned nil; '..tostring(cy_details))
      -- A completed loading leg can still be STATUS_P on a short local
      -- portal path. Complete its Cybersyn provider bookkeeping here;
      -- do not demand any minimum track/portal distance.
      local advanced,detail
      if Dispatch.present() then
        advanced,detail=Dispatch.complete_requester_departure(train,station)
      end
      if not advanced then
        advanced,detail=Dispatch.complete_provider_departure(train,station)
      end
      if advanced then
        Debug.note(id,'CYBERSYN-HANDOFF-SUCCESS',tostring(detail))
        route=Dispatch.resolve_at_portal(train,station)
        if not route then
          Debug.note(id,'ROUTE-FAILED','Cybersyn handoff succeeded but destination route missing')
          Logging.chat("error", '[IPT] Train '..id..' Cybersyn handoff succeeded, but no destination portal was resolved.')
          return
        end
      else
        Logging.issue(id,train,"warning", '[IPT] Train '..id..' transfer withheld: '..tostring(detail)..'.')
        return
      end
    end
    if not route then route, reason = Route.resolve(train, station) end
    if not route then
      Logging.issue(id,train,"warning", "[IPT] Train " .. id .. " not routed: " .. tostring(reason))
      return
    end
    if route.waiting_for_capacity then
      storage.ipt.cooldown[id] = game.tick + 60
      Debug.note(id, 'PORTAL-WAIT', 'reason=arrival-capacity target_surface=' .. route.target_surface.name .. ' retry_ticks=60')
      return
    end
    Debug.note(id,'ROUTE-SELECTED', 'source='..station.backer_name..' destination='..route.target_portal.backer_name
      ..' status='..tostring(route.expected_status)..' next='..tostring(route.station_name))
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
        station, route.schedule_index, route.target_stop, lane, budget)
      if result=="source-power" or result=="arrival-power" then
        excluded[lane_id]=true
        local alternate
        if result=="arrival-power" then
          alternate=Network.select_portal(route.target_surface,route.target_stop,station.force,"arrival",nil,false,excluded)
        end
        if not alternate then
          PortalWait.hold(train,station)
          storage.ipt.cooldown[id]=game.tick+60
          Debug.note(id,'PORTAL-WAIT','reason='..result..' destination='..route.target_portal.backer_name..' retry_ticks=60')
          return
        end
        route.target_portal=alternate
      elseif result=="pending" then
        PortalWait.hold(train,station)
        queue_search(train,search)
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
      Logging.clear_issue(id)
      Network.mark_used(route.target_portal)
      -- On success, play a short effect at the departure and arrival portals.
      -- Errors in optional feedback must never interrupt a completed transfer.
      pcall(Effects.trigger, station, placement.departure_surge)
      if new_train and new_train.valid then
        pcall(Effects.arrival, route.target_portal, new_train)
        Debug.link(id,new_train,route.target_surface.name)
        if placement then
          Debug.note(new_train.id,'PLACEMENT',string.format('offset=(%.2f,%.2f) attempts=%d',
            placement.dx,placement.dy,placement.attempts))
        end
        storage.ipt.cooldown[new_train.id] = game.tick + 180
        local cleaned,repaired,why
        if route.expected_status then
          cleaned,repaired,why=pcall(Dispatch.after_transfer,new_train,route)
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
      if train.valid then PortalWait.hold(train, station) end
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
script.on_event(defines.events.on_train_changed_state, function(event)
  local train=event.train
  if defines.train_state and train.valid and train.state==defines.train_state.no_path
    and Debug.verbose() and Cybersyn.managed(train.id) then
    Debug.observe(train,'entered no_path')
  end
  try_transfer(event)
end)
script.on_nth_tick(1,function(event)
  Effects.update(event.tick)
  local queue=storage.ipt.search_queue
  if not queue then return end
  local job=queue[queue.first]
  queue[queue.first]=nil
  queue.by_id[job.id]=nil
  queue.first=queue.first+1
  if queue.first>queue.last then storage.ipt.search_queue=nil end
  if job.train.valid then try_transfer({train=job.train,search=job.search}) end
end)

-- Retry stationary trains even when no new train-state event is emitted.
script.on_nth_tick(30, function()
  Capacity.ensure_fresh()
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
