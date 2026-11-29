local Logging = require("scripts.logging")
-- Cybersyn 2.1.2 cross-surface dispatcher bridge.
-- Registers IPT endpoints with Cybersyn and prepends a portal order at each delivery stage.
-- Does not modify Cybersyn source code. All operations occur in deterministic control-stage events.
local M={}
local Network=require('scripts.network')
local Debug=require('scripts.debug')
local Display=require('scripts.display')
local function has(fn) return remote.interfaces.cybersyn and remote.interfaces.cybersyn[fn] end
local function call(fn,...) return remote.call('cybersyn',fn,...) end
local function pairkey(a,b) if a>b then a,b=b,a end return a..'|'..b end
local function valid(e) return e and e.valid end
local function portals()
 local all={}
 for _,entry in pairs(storage.ipt.portals or {}) do
  local e=entry.entity
  if valid(e) and Network.is_portal(e) and e.connected_rail then all[#all+1]=e end
 end
 table.sort(all,function(a,b) return a.unit_number<b.unit_number end)
 return all
end
function M.present() return has('read_global') and has('write_global') and has('get_train') end
function M.sync()
 if not M.present() then return false,'Cybersyn interface unavailable' end
 local all=portals()
 local old=call('read_global','connected_surfaces') or {}
 local fresh={}
 for key,t in pairs(old) do
  fresh[key]={}
  for k,v in pairs(t) do
   -- Rebuild IPT-owned links from current OUT/IN portals only.
   -- Never preserve obsolete IPT connections (including removed old endpoints).
   if type(k) ~= "string" or k:sub(1,4) ~= "ipt/" then
    if not (v.entity1 and Network.is_portal(v.entity1)) and
       not (v.entity2 and Network.is_portal(v.entity2)) then fresh[key][k]=v end
   end
  end
 end
 -- Classify once per force/surface instead of rescanning every portal pair.
 local groups, forces = {}, {}
 for _, portal in ipairs(all) do
   local force = portal.force.name
   if not groups[force] then groups[force]={}; forces[#forces+1]=force end
   local surface = portal.surface.index
   local group = groups[force][surface]
   if not group then group={first=portal}; groups[force][surface]=group end
   if Network.is_departure(portal) then group.departure=true end
   if Network.is_arrival(portal) then group.arrival=true end
 end
 table.sort(forces)
 local registered=0
 for _, force in ipairs(forces) do
   local surfaces={}
   for surface, group in pairs(groups[force]) do
     if group.departure and group.arrival then surfaces[#surfaces+1]=surface end
   end
   table.sort(surfaces)
   for i=1,#surfaces do for j=i+1,#surfaces do
     local a,b=groups[force][surfaces[i]].first,groups[force][surfaces[j]].first
     if a.unit_number>b.unit_number then a,b=b,a end
     local k=pairkey(surfaces[i],surfaces[j])
     local t=fresh[k] or {};fresh[k]=t
     local n='ipt/'..k
     local previous=t[n]
     if not previous then registered=registered+1 end
     -- Preserve the same lowest-ID representative pair used by earlier builds.
     if not previous or a.unit_number<previous.entity1.unit_number
       or (a.unit_number==previous.entity1.unit_number and b.unit_number<previous.entity2.unit_number) then
       t[n]={entity1=a,entity2=b}
     end
   end end
 end
 if not call('write_global',fresh,'connected_surfaces') then return false,'Cybersyn rejected connection update' end
 storage.ipt.cybersyn_links=registered
 return true,registered
end
local function get_target(rec,status)
 local id,method
 if status==1 then id=rec.p_station_id;method='get_station'
 elseif status==3 then id=rec.r_station_id;method='get_station'
 elseif status==5 or status==6 then id=rec.depot_id;method='get_depot'
 elseif status==7 then id=rec.refueler_id;method='get_refueler' end
 if not id or not has(method) then return nil end
 local st=call(method,id)
 return st and st.entity_stop
end
function M.local_delivery(id,rec)
 if not M.present() then return false end
 rec=rec or call('get_train',id)
 local known=storage.ipt.local_deliveries
 if not rec then
  if known then known[id]=nil end
  return false
 end
 local pickup=get_target(rec,1)
 local dropoff=get_target(rec,3)
 if valid(pickup) and valid(dropoff) then
  if pickup.surface.index==dropoff.surface.index then
   if not known then known={}; storage.ipt.local_deliveries=known end
   known[id]=true
  elseif known then known[id]=nil end
 elseif rec.status==1 or rec.status==0 then
  if known then known[id]=nil end
 end
 return known and known[id] or false
end
-- The return destination MUST be the depot Cybersyn assigned to this train,
-- identified by its exact depot_id. Never select a different depot by name,
-- position or station order. Cybersyn itself may update depot_id if that depot
-- is removed; IPT follows that authoritative record only.
local function original_depot(cy)
 if not cy or not cy.depot_id then return nil end
 return get_target(cy,5)
end
local function stage_target(rec,train,status)
 if status==5 or status==6 then return original_depot(rec) end
 return get_target(rec,status)
end
function M.destination(train)
 if not M.present() then return nil end
 local rec=call('get_train',train.id)
 if not rec then return nil end
 local target=stage_target(rec,train,rec.status)
 if valid(target) then return target end
 return nil
end
-- Cybersyn emits temporary named schedule orders (including virtual-signal
-- decorated names). Those are NOT normal station records, and a train may
-- already have a stale IPT stop appended by a previous IPT version.
local function is_ipt_order(record)
 return Network.is_portal_order(record)
end
local function copy_records_without_ipt(schedule)
 local records={}
 local current=schedule.current or 1
 local adjusted=current
 for i,record in ipairs(schedule.records) do
  if is_ipt_order(record) then
   if i<current then adjusted=adjusted-1 end
  else records[#records+1]=record end
 end
 if adjusted<1 then adjusted=1 end
 if adjusted>#records then adjusted=#records end
 return records,adjusted
end
-- Portal selection is proximity based. There is no minimum provider distance;
-- the Cybersyn handoff at arrival handles trains whose portal path is short.
-- Find the Cybersyn stage by actual station identity, not by the schedule's
-- current index. The current index can point at U while the train is still on
-- the provider surface en route to L after a cross-surface clone.
local function stage_index(records, target, status)
 if not valid(target) then return nil end
 local matches={}
 for i,r in ipairs(records) do
  if not is_ipt_order(r) and r.station == target.backer_name then
   matches[#matches+1]=i
  end
 end
 if #matches==0 then return nil end
 if status==3 then return matches[#matches] end
 return matches[1]
end
-- Cybersyn stays in STATUS_P (2) while a loaded provider train cannot
-- find a path to the requester. Its STATUS_TO_R (3) transition is normally
-- emitted only once the train actually departs the provider. Detect this
-- specific deadlock from Factorio's *active* schedule record, not from cargo
-- quantity: a partly loaded wagon must NEVER depart just because it contains
-- some items.
local function requester_order(records, index, requester)
 local active=records[index]
 if not active then return false end
 if active.station==requester.backer_name then return true end
 -- Cybersyn can precede the temporary U stop with a direct-to-rail waypoint.
 -- It is only safe to consider that a requester leg if the waypoint is the
 -- requester's connected rail (and not some unrelated inserted rail stop).
 if active.rail and valid(requester.connected_rail)
    and active.rail==requester.connected_rail then
  local next_record=records[index+1]
  if next_record and next_record.station==requester.backer_name then return true end
 end
 return false
end

local function queue_departure(train, stock, target, index)
 local portal=Network.select_portal(stock.surface,stock,stock.force,'departure',train)
 if portal and Network.select_portal(target.surface,target,stock.force,'arrival',nil,true) then
  local added=train.get_schedule().add_record{index={schedule_index=index},
   station=portal.backer_name,temporary=true,wait_conditions={{type='time',compare_type='and',ticks=1}}}
  if added then Network.mark_used(portal) end
 end
end

local set_schedule -- forward declaration for route_local_stage
-- Cybersyn 2.1.2 only registers arrival at provider/requester when the
-- train first waits on a *rail waypoint* matching stop.connected_rail.
-- Arriving at a normal named L/U stop does not call on_train_arrives_station.
-- Insert the same one-tick rail waypoint used by Cybersyn's SE bridge, but
-- only once the rolling stock is physically on the destination surface.
local function approach_index(records, named_index, target)
 if not valid(target) or not valid(target.connected_rail) then return nil end
 local prior=records[named_index-1]
 if prior and prior.rail==target.connected_rail then return named_index-1 end
 return nil
end
local function with_approach(records, named_index, target)
 if not valid(target.connected_rail) then return nil,'Cybersyn destination has no connected rail' end
 local existing=approach_index(records,named_index,target)
 if existing then return existing,false end
 table.insert(records,named_index,{
   rail=target.connected_rail,
   rail_direction=target.connected_rail_direction,
   temporary=true,
   wait_conditions={{type='time',compare_type='and',ticks=1}}
 })
 return named_index,true
end
-- Keep this rail waypoint active until the arrival event advances Cybersyn
-- from TO_P to P (or TO_R to R).  Do not reset to the named stop each tick.
local function route_local_stage(train, sch, records, stage, target, status)
 local needs_approach=status==1 or status==3 or status==7
 if not needs_approach then
   if stage==(sch.current or 1) and #records==#sch.records then
     if train.manual_mode then train.manual_mode=false end
     return true,'Stage already active'
   end
   return set_schedule(train,records,stage)
 end
 local old_waypoint=approach_index(records,stage,target)
 if old_waypoint then
   local active=sch.records[sch.current or 1]
   if active and active.rail==target.connected_rail then
     if train.manual_mode then train.manual_mode=false end
     return true,'Cybersyn arrival waypoint active'
   end
   if sch.current==stage and #records==#sch.records then
     -- Already advanced past the waypoint. Never cause an artificial second
     -- arrival or unload by resetting this schedule from a periodic tick.
     if train.manual_mode then train.manual_mode=false end
     return true,'Cybersyn arrival waypoint already passed'
   end
   return set_schedule(train,records,old_waypoint)
 end
 local via,inserted=with_approach(records,stage,target)
 if not via then return false,inserted end
 Debug.note(train.id,'CYBERSYN-APPROACH',
   'status='..tostring(status)..' surface='..target.surface.name..
   ' waypoint='..tostring(target.connected_rail.unit_number)..
   ' station='..target.backer_name)
 return set_schedule(train,records,via)
end

set_schedule=function(train, records, current)
 if not records[current] then return false,'Stage record index missing' end
 local ok,err=pcall(function()
  train.schedule={current=current,records=records}
  train.manual_mode=false
 end)
 if not ok then return false,'Schedule update refused: '..tostring(err) end
 return true
end
-- Remove stale IPT stops while keeping L/U cargo wait conditions untouched.
-- Only repair the active stage; never jump over loading or unloading.
local function repair_delivery(train,cy)
 local stock=train.front_stock
 if not valid(stock) then return false,'Missing front stock' end
 local sch=train.schedule
 if not (sch and sch.records and #sch.records>0) then return false,'Missing schedule' end

 -- Queue the local OUT while the provider still owns the loading wait.
 -- Otherwise Factorio can try the remote requester before the next repair.
 if cy.status==2 then
  local requester=get_target(cy,3)
  if not valid(requester) then return false,'Provider has no requester' end
  if requester.surface.index==stock.surface.index then return true,'Same-surface requester' end
  local active=sch.records[sch.current or 1]
  if Network.is_portal_order(active, stock.surface, true) then
   return M.route_train(train.id,3)
  end
  local current=sch.current or 1
  if not requester_order(sch.records,current,requester) then
    local provider=get_target(cy,1)
    if active and valid(provider) and active.station==provider.backer_name
      and not train.manual_mode and train.station==provider
      and requester_order(sch.records,current+1,requester) then
      queue_departure(train,stock,requester,current+1)
    end
    Debug.note(train.id,'PROVIDER-WAIT','status=2 active='..tostring(active and active.station)..' requester='..tostring(requester.backer_name))
    return true,'Provider still loading'
  end
  Debug.note(train.id,'PROVIDER-DEPART','status=2 active requester; routing to departure portal')
  return M.route_train(train.id,3)
 end
 -- Requester has completed unloading and its next *active* order is
 -- a registered depot on another surface. Send it through the LOCAL portal
 -- while preserving Cybersyn's final station order; never skip U's unload.
 if cy.status==4 then
  local active=sch.records[sch.current or 1]
  if Network.is_portal_order(active, stock.surface, true) then
   return M.route_train(train.id,5)
  end
  local requester=get_target(cy,3)
  if not valid(requester) then return false,'Requester missing' end
  if active and active.station==requester.backer_name then
   -- Queue the local OUT while U still owns the cursor and its unload waits.
   -- Editing only the next record leaves the current inactivity timer running.
   local next_index=(sch.current or 1)+1
   local following=sch.records[next_index]
   if not train.manual_mode and train.station==requester and following and following.station
      and not Network.is_portal_order(following) then
    local depot=original_depot(cy)
    if valid(depot) and depot.surface.index~=stock.surface.index and following.station==depot.backer_name then
     queue_departure(train,stock,depot,next_index)
    end
   end
   return true,'Requester still unloading'
  end
  local target=original_depot(cy)
  if not valid(target) then return true,'Original Cybersyn depot_id is unavailable; no alternative depot will be selected'
  end
  if target.surface.index==stock.surface.index then
   return true,'Return depot is on this surface; Cybersyn controls the leg'
  end
  if next(train.get_contents())~=nil or next(train.get_fluid_contents())~=nil then
   return true,'Requester cargo not yet empty'
  end
  Debug.note(train.id,'REQUESTER-RETURN',
   'status=4 requester complete: target='..target.surface.name..'/'..target.backer_name)
  return M.route_train(train.id,5)
 end
 if not (cy.status==1 or cy.status==3 or cy.status==5 or cy.status==6 or cy.status==7) then
  return true,'Cybersyn is at a station'
 end
 local target=stage_target(cy,train,cy.status)
 if not valid(target) then return false,'Cybersyn stage destination unavailable' end
 -- Do not prematurely switch to U on the provider surface or Depot on the wrong surface.
 if stock.surface.index~=target.surface.index then return M.route_train(train.id) end
 local records,current=copy_records_without_ipt(sch)
 local stage=stage_index(records,target,cy.status)
 if not stage then return false,'Missing '..target.backer_name..' order: Cybersyn is '..tostring(cy.status)..' but train schedule has advanced; restart delivery if this train arrived before v0.5.7' end
 return route_local_stage(train,sch,records,stage,target,cy.status)
end
-- Only pause deliveries that IPT has routed across surfaces. Cybersyn remains
-- authoritative about replacement stops; never infer a new assignment by name.
local function leg_stage(status)
 if status==2 then return 3 end
 if status==4 or status==6 then return 5 end
 return status
end

local function assignment_id(cy,stage)
 if stage==1 then return cy.p_station_id end
 if stage==3 then return cy.r_station_id end
 if stage==5 then return cy.depot_id end
 if stage==7 then return cy.refueler_id end
end

M.skipped="outside portal route"
local function track_delivery(train,cy,stage)
 if not train or not train.valid then return end
 storage.ipt.routed_entities = storage.ipt.routed_entities or {}
 local tracked=storage.ipt.routed_entities[train.id]
 if not tracked then
  tracked={entity=train}
  storage.ipt.routed_entities[train.id]=tracked
 end
 tracked.stage=leg_stage(stage)
 tracked.assignment=assignment_id(cy,tracked.stage)
 return tracked
end

function M.repair_stage(train,record)
 if not M.present() or not valid(train) then return true,M.skipped end
 local cy=record or call('get_train',train.id)
 if cy and M.local_delivery(train.id,cy) then
  local owned=storage.ipt.routed_entities
  if owned and owned[train.id] then
   if owned[train.id].held then train.manual_mode=false end
   owned[train.id]=nil
   Logging.clear_issue("assignment/"..train.id)
  end
  return true,M.skipped
 end
 local required=cy and leg_stage(cy.status)
 local assignment=cy and assignment_id(cy,required)
 local target=assignment and get_target(cy,required)
 local stock=train.front_stock
 local owned=storage.ipt.routed_entities
 local tracked=owned and owned[train.id]
 local same_leg=tracked and tracked.stage==required and tracked.assignment==assignment and tracked.stage~=nil
 local remote_leg=valid(stock) and valid(target) and stock.surface.index~=target.surface.index
 -- A clone's landing schedule is finished by after_transfer. Later local legs
 -- belong to Cybersyn, even when this train previously used a portal.
 if not remote_leg and not (same_leg and not valid(target)) then
  if tracked then
   if tracked.held and valid(target) then train.manual_mode=false end
   owned[train.id]=nil
   Logging.clear_issue("assignment/"..train.id)
  end
  return true,M.skipped
 end
 if remote_leg and not same_leg and Network.route_capacity(stock,target)==0 then return true,M.skipped end
 if tracked then
  if same_leg and not valid(target) then
   if not train.manual_mode then train.manual_mode=true; tracked.held=true end
   local role=({[1]="pickup",[3]="drop-off",[5]="depot",[7]="refueler"})[required]
   local why="[IPT] Train "..train.id.." is missing its assigned "..role..". Restore the Cybersyn assignment to continue."
   Logging.issue("assignment/"..train.id,train,"warning",why)
   return false,why
  end
  if tracked.held then
   local ok,why=repair_delivery(train,cy)
   if ok then
    tracked.held=nil
    train.manual_mode=false
    Logging.clear_issue("assignment/"..train.id)
   end
   return ok,why
  end
 end
 return repair_delivery(train,cy)
end

-- override_status=3 is used ONLY for a finished provider loading leg still
-- reported as STATUS_P by Cybersyn. It does not modify Cybersyn's status.
function M.route_train(train_id, override_status)
 if not M.present() then return false,'Cybersyn unavailable' end
 local rec=call('get_train',train_id)
 if not rec or not rec.entity or not rec.entity.valid then return false,'No active train' end
 if M.local_delivery(train_id,rec) then return false,M.skipped end
 local train=rec.entity
 local stage_status=override_status or rec.status
 if override_status and not ((rec.status==2 and override_status==3) or
   (rec.status==4 and override_status==5)) then
  return false,'Unsafe Cybersyn stage override'
 end
 local target=stage_target(rec,train,stage_status)
 if not valid(target) then return false,'No target stop for current status' end
 local stock=train.front_stock
 if not valid(stock) then return false,'No rolling stock' end
 local sch=train.schedule
 if not sch or not sch.records or #sch.records==0 then return false,'Train schedule missing' end
 if rec.status==4 and override_status==5 then
  local requester=get_target(rec,3)
  local active=sch.records[sch.current or 1]
  if not valid(requester) or (active and active.station==requester.backer_name) then
   return false,'Requester unloading order has not completed'
  end
  if next(train.get_contents())~=nil or next(train.get_fluid_contents())~=nil then
   return false,'Requester cargo remains; return withheld'
  end
 end
 local records,current=copy_records_without_ipt(sch)
 if #records==0 then return false,'No Cybersyn stop records' end
 local stage=stage_index(records,target,stage_status)
 if not stage then return false,'No Cybersyn order matches active destination '..target.backer_name end
 if stock.surface.index==target.surface.index then
  return true,M.skipped
 end
 local source=Network.select_portal(stock.surface,stock,stock.force,'departure',train)
 local destination=Network.select_portal(target.surface,target,stock.force,'arrival',nil,true)
 if not source or not destination then
   Debug.note(train_id,'NO-PORTAL','source='..stock.surface.name..' destination='..target.surface.name
     ..' local='..tostring(source and source.backer_name)..' remote='..tostring(destination and destination.backer_name))
   return false,'Missing departure portal on '..stock.surface.name..' or arrival portal on '..target.surface.name
 end
 -- Idempotence matters for multiplayer: the periodic repair must not keep
 -- overwriting a train's live schedule while it is already heading to a portal.
 local active=sch.records[sch.current or 1]
 if is_ipt_order(active) and active.station==source.backer_name then
  if train.manual_mode then train.manual_mode=false end
  return true,'Already routed to departure portal'
 end
 if train.station==source then return true,'Already at departure portal' end
 -- Always insert before the actual ACTIVE Cybersyn stage (L, U or depot),
 -- irrespective of stale schedule.current pointing to the wrong stop.
 -- IPT portal transit must not impose an inactivity hold on a train.
 -- A one-tick time condition still gives on_train_changed_state a station
 -- arrival event to transfer safely, without touching Cybersyn's L/U waits.
 table.insert(records,stage,{station=source.backer_name,temporary=true,
   wait_conditions={{type='time',compare_type='and',ticks=1}}})
 local ok,why=set_schedule(train,records,stage)
 if not ok then return false,why end
 track_delivery(train,rec,stage_status)
 Network.mark_used(source)
 storage.ipt.cybersyn_routed=(storage.ipt.cybersyn_routed or 0)+1
 Debug.note(train_id,'PORTAL-INSERTED','status='..tostring(stage_status)..' via='..source.backer_name..' target='..target.backer_name)
 Logging.chat("info", '[IPT] Train '..train_id..' -> '..source.backer_name..' ('..source.surface.name..' -> '..target.surface.name..')')
 return true,'Via '..source.backer_name..' to '..target.surface.name
end
-- Called after successful transfer; old-surface temporary rail waypoints
-- cannot be followed from a different surface. Keep named Cybersyn orders
-- intact, and let Cybersyn continue controlling the current delivery stage.
function M.after_transfer(train, route)
 if not (train and train.valid) then return false,'Train invalid after clone' end
 if not route or not valid(route.target_stop) then
   return M.repair_stage(train)
 end
 if train.front_stock.surface.index~=route.target_stop.surface.index then
   return false,'Destination surface mismatch after transfer'
 end
 local cy=call('get_train',train.id)
 if not cy then return false,'Cybersyn record missing after transfer' end
 track_delivery(train,cy,route.expected_status)
 -- A train sent to provider L must still be TO_P when it arrives. We know
 -- this from the pre-transfer record, not the possibly advanced cursor.
 -- Never rewind a completed delivery or a train that has already reached L.
 if route.expected_status==1 and cy.status==3 then
   if train.get_item_count()==0 and next(train.get_fluid_contents())==nil then
     local wrote=call('write_global',1,'trains',train.id,'status')
     if not wrote then return false,'Cannot restore provider stage in Cybersyn' end
   else
     return false,'Cybersyn advanced to unloading while inbound train has cargo; held for inspection'
   end
 elseif cy.status~=route.expected_status then
   return false,'Cybersyn stage changed during transfer: expected '..tostring(route.expected_status)..' got '..tostring(cy.status)
 end
 local sch=train.schedule
 if not (sch and sch.records) then return false,'Destination schedule missing' end
 local records=copy_records_without_ipt(sch)
 local idx=stage_index(records,route.target_stop,route.expected_status)
 if not idx then
   -- The original schedule carried the correct Cybersyn wait conditions.
   -- Restore that exact order rather than fabricating a cargo condition.
   if not route.expected_record or route.expected_record.station~=route.target_stop.backer_name then
     return false,'Required '..route.target_stop.backer_name..' order was removed and cannot be safely restored'
   end
   idx=1
   table.insert(records,idx,route.expected_record)
 end
 -- The cloned train is now on the correct surface.  Re-create the
 -- temporary rail approach Cybersyn requires to register station arrival.
 -- Without it the train can load/unload while Cybersyn stays at TO_P/TO_R.
 local landing_index=idx
 if route.expected_status==1 or route.expected_status==3 or route.expected_status==7 then
   local via,added=with_approach(records,idx,route.target_stop)
   if not via then return false,added end
   landing_index=via
   Debug.note(train.id,'POST-TRANSFER-APPROACH',
     'status='..route.expected_status..' rail='..tostring(route.target_stop.connected_rail.unit_number)
     ..' stop='..route.target_stop.backer_name)
 end
 local ok,why=set_schedule(train,records,landing_index)
 if not ok then return false,why end
 return true,'Restored Cybersyn approach to '..route.target_stop.backer_name
end

function M.describe(train_id)
 if not M.present() then return 'Cybersyn interface missing' end
 local cy=call('get_train',train_id)
 if not cy or not valid(cy.entity) then return 'Train is not registered with Cybersyn' end
 local train=cy.entity
 local sch=train.schedule
 local current=sch and sch.current or 0
 local r=sch and sch.records and sch.records[current]
 local provider=get_target(cy,1)
 local requester=get_target(cy,3)
 local target=stage_target(cy,train,cy.status)
 local route_status=cy.status==2 and 3 or cy.status
 local expected=stage_target(cy,train,route_status)
 local records=sch and sch.records or {}
 local stage=valid(expected) and stage_index(records,expected,route_status) or nil
 local function label(e) return valid(e) and (e.surface.name..' / '..e.backer_name) or 'none' end
 local current_name=(r and (r.station or (r.rail and 'rail waypoint') or 'unnamed')) or 'none'
 local surface=(train.front_stock and train.front_stock.valid and train.front_stock.surface.name) or 'unknown'
 return 'status='..tostring(cy.status)..' surface='..surface..' manual='..tostring(train.manual_mode)
  ..' current='..tostring(current)..'/'..tostring(#records)..' ['..tostring(current_name)..']'
  ..' stage_record='..tostring(stage)..' provider='..label(provider)
  ..' requester='..label(requester)..' target='..label(target)
end

local function warn_delivery_limits(rec)
 local provider, requester = get_target(rec,1), get_target(rec,3)
 if not (valid(provider) and valid(requester)) or provider.surface.index == requester.surface.index then return end
 local slots = Network.route_capacity(provider, requester)
 for _,station in ipairs({provider, requester}) do
  local key = "capacity/"..station.unit_number.."/"..provider.surface.index.."/"..requester.surface.index
  if station.trains_limit > slots then
   local limit = station.trains_limit == 4294967295 and "unlimited" or tostring(station.trains_limit)
   Logging.issue(key,station,"warning","[IPT] "..station.backer_name.." on "..station.surface.name
    .." has limit "..limit.." for "..slots.." portal pairs from "..provider.surface.name.." to "..requester.surface.name
    ..". Adjust the station limit or add portals.")
  else Logging.clear_issue(key) end
 end
end

function M.on_status(e)
 local ok,success,detail=pcall(function()
  local rec=call('get_train',e.train_id)
  if rec and rec.entity then
   local success,detail=M.repair_stage(rec.entity,rec)
   if detail~=M.skipped then warn_delivery_limits(rec) end
   return success,detail
  end
  return true,M.skipped
 end)
 if ok and detail==M.skipped then return end
 Debug.note(e.train_id,'CYBERSYN-STATUS-EVENT',tostring(e.old_status)..' -> '..tostring(e.new_status)..' repair='..tostring(success)..' '..tostring(detail))
 if not ok then Logging.file("error", "Schedule integration error: "..tostring(success)); Logging.chat("error", '[IPT] Schedule integration error: '..tostring(success))
 elseif not success then Logging.file("warning", "Train "..e.train_id..": "..tostring(detail)); Logging.chat("warning", '[IPT] Train '..e.train_id..': '..tostring(detail)) end
end
-- Cybersyn 2.1.2 can fail to detect provider departure on a very short
-- provider->portal route. Instead of demanding a second, distant portal,
-- finalize only a *completed* loading leg, when the train is stopped at its
-- portal and has the requester as the next Cybersyn order.
--
-- Cybersyn exposes the reservation helper, but not the on_train_leaves_stop
-- function itself. This compatibility shim mirrors that function's relevant
-- provider bookkeeping.
-- Never run for another version or a partially loaded train.
local function complete_cargo(train, manifest)
 if type(manifest)~='table' or #manifest==0 then return false,'No delivery manifest' end
 local items={}
 local fluids=train.get_fluid_contents()
 -- Verify actual contents by item name AND quality, not merely total wagon
 -- contents (which might include unrelated items). This prevents accidentally
 -- dispatching a full train containing the wrong product.
 for _,carriage in ipairs(train.cargo_wagons) do
  local inv=carriage.get_inventory(defines.inventory.cargo_wagon)
  if inv then
   for _,stack in pairs(inv.get_contents()) do
    local quality=stack.quality
    if type(quality)=='table' or type(quality)=='userdata' then quality=quality.name end
    local key=stack.name..'/'..tostring(quality or 'normal')
    items[key]=(items[key] or 0)+stack.count
   end
  end
 end
 for _,item in ipairs(manifest) do
  if type(item.count)~='number' or item.count<=0 then return false,'Invalid manifest amount' end
  if item.type=='fluid' then
   if (fluids[item.name] or 0)+0.01<item.count then
    return false,'Provider fluid not yet complete ('..item.name..')'
   end
  else
   local key=item.name..'/'..tostring(item.quality or 'normal')
   if (items[key] or 0)<item.count then
    return false,'Provider cargo not yet complete ('..item.name..' '..tostring(items[key] or 0)..'/'..item.count..')'
   end
  end
 end
 return true
end
local function clear_cybersyn_output(comb)
 if not valid(comb) then return end
 local ok,out=pcall(call,'read_global','to_output',comb.unit_number)
 if ok and valid(out) then
  local behavior=out.get_or_create_control_behavior()
  local section=behavior and behavior.get_section(1)
  if section then section.filters={} end
 end
end
local function clear_provider_outputs(station)
 -- Same hidden constant-combinator outputs used by Cybersyn's set_comb1
 -- and unset_wagon_combs helpers. Never touch the player's input signals.
 clear_cybersyn_output(station.entity_comb1)
 for _,comb in pairs(station.wagon_combs or {}) do
  clear_cybersyn_output(comb)
 end
end
local function release_cargo_filters(train)
 for _,carriage in ipairs(train.cargo_wagons) do
  local inv=carriage.get_inventory(defines.inventory.cargo_wagon)
  if inv then
   for i=1,inv.get_bar()-1 do inv.set_filter(i,nil) end
   inv.set_bar()
  end
 end
end
function M.complete_provider_departure(train,portal)
 if not M.present() or not (train and train.valid) then return false,'Cybersyn unavailable' end
 local cy=call('get_train',train.id)
 if not cy or cy.status~=2 then return false,'Cybersyn not at provider stage' end
 if not valid(portal) or train.station~=portal or train.speed~=0 or train.manual_mode then
  return false,'Train is not automatically stopped at an IPT portal'
 end
 local stock=train.front_stock
 local provider=get_target(cy,1)
 local requester=get_target(cy,3)
 if not valid(stock) or not valid(provider) or not valid(requester) then
  return false,'Provider/requester entity missing'
 end
 if provider.surface.index~=portal.surface.index or requester.surface.index==portal.surface.index then
  return false,'Not a provider-to-cross-surface-requester journey'
 end
 local sch=train.schedule
 if not (sch and sch.records) then return false,'Missing Cybersyn schedule' end
 local current=sch.current or 1
 local active=sch.records[current]
 local heading_to_requester=requester_order(sch.records,current,requester) or
  (is_ipt_order(active) and active.station==portal.backer_name
   and requester_order(sch.records,current+1,requester))
 if not heading_to_requester then return false,'Requester U is not the next active delivery order' end
 if stage_index(sch.records,provider,1) then return false,'Provider L loading order still exists' end
 local enough,why=complete_cargo(train,cy.manifest)
 if not enough then return false,why end
 local station=call('get_station',cy.p_station_id)
 if not station or not valid(station.entity_comb1) then
  return false,'Provider combinator missing; Cybersyn state not modified'
 end
 if not has('remove_manifest_from_station_deliveries') then
  return false,'Cybersyn manifest cleanup interface unavailable'
 end
 -- Check the reservation before applying changes, avoiding double cleanup.
 if not station.deliveries_total or station.deliveries_total<=0 then
  return false,'Provider has no active reservation to release'
 end
 -- One-shot handoff: apply normal Cybersyn provider reservation cleanup,
 -- then change status. If the status update fails, restore the reservation.
 local ok,err=pcall(call,'remove_manifest_from_station_deliveries',cy.p_station_id,cy.manifest,1)
 if not ok then return false,'Provider reservation cleanup failed: '..tostring(err) end
 local wrote=false
 local write_ok,write_result=pcall(call,'write_global',3,'trains',train.id,'status')
 wrote=write_ok and write_result==true
 if not wrote then
  pcall(call,'remove_manifest_from_station_deliveries',cy.p_station_id,cy.manifest,-1)
  return false,'Could not complete Cybersyn status update; reservation restored'
 end
 -- Departure outputs and wagon filters must no longer advertise loading.
 -- These are best-effort after the irreversible status/reservation handoff.
 local output_ok,output_err=pcall(clear_provider_outputs,station)
 if cy.has_filtered_wagon then
  local filters_ok,filters_err=pcall(release_cargo_filters,train)
  if filters_ok then pcall(call,'write_global',nil,'trains',train.id,'has_filtered_wagon')
  else Debug.note(train.id,'PROVIDER-FILTER-WARNING',tostring(filters_err)) end
 end
 pcall(call,'write_global',nil,'trains',train.id,'stuck_departure')
 if not output_ok then Debug.note(train.id,'PROVIDER-OUTPUT-WARNING',tostring(output_err)) end
 local updated=call('get_train',train.id)
 if not updated or updated.status~=3 then
  return false,'Cybersyn handoff status verification failed'
 end
 Debug.note(train.id,'PROVIDER-HANDOFF',
  'Cybersyn 2->3 after completed cargo: provider='..provider.backer_name..
  ' requester='..requester.backer_name..' portal='..portal.backer_name)
 return true,'Cybersyn provider departure finalized at existing portal'
end
-- Cybersyn 2.1.2 can also keep STATUS_R (4) when a completed
-- unloading leg points to a depot on another surface. Its normal departure
-- callback cannot fire without a usable path. This conservative fallback
-- only finalizes a fully emptied delivery at its actual departure portal;
-- it goes to the currently scheduled registered depot, which may have
-- changed since dispatch. Refueler routes are handled by status 7 normally.
function M.complete_requester_departure(train,portal)
 if not M.present() or not (train and train.valid) then return false,'Cybersyn unavailable' end
 local cy=call('get_train',train.id)
 if not cy or cy.status~=4 then return false,'Cybersyn not at requester stage' end
 if not valid(portal) or train.station~=portal or train.speed~=0 or train.manual_mode then
  return false,'Train is not automatically stopped at an IPT portal'
 end
 local requester=get_target(cy,3)
 local target=original_depot(cy)
 if not valid(requester) or not valid(target) then
  return false,'Requester or registered scheduled return depot unavailable'
 end
 if requester.surface.index~=portal.surface.index or target.surface.index==portal.surface.index then
  return false,'Not a cross-surface return journey'
 end
 local sch=train.schedule
 if not (sch and sch.records) then return false,'Missing Cybersyn schedule' end
 local current=sch.current or 1
 local active=sch.records[current]
 if not (active and is_ipt_order(active) and active.station==portal.backer_name) then
  return false,'Return portal is not the active schedule order'
 end
 local next_record=sch.records[current+1]
 if not (next_record and next_record.station==target.backer_name) then
  return false,'Return depot is not the next active order'
 end
 if stage_index(sch.records,requester,3) then
  return false,'Requester U unloading order still exists'
 end
 if next(train.get_contents())~=nil or next(train.get_fluid_contents())~=nil then
  return false,'Train still contains cargo; unloading not complete'
 end
 if not cy.manifest or not cy.r_station_id then
  return false,'Requester manifest missing; refusing unsafe delivery cleanup'
 end
 local station=call('get_station',cy.r_station_id)
 if not station or not valid(station.entity_comb1) then
  return false,'Requester combinator missing; Cybersyn state untouched'
 end
 if not has('remove_manifest_from_station_deliveries') then
  return false,'Cybersyn reservation cleanup unavailable'
 end
 if not station.deliveries_total or station.deliveries_total<=0 then
  return false,'Requester has no active reservation to release'
 end
 -- Preserve the current manifest until its reservation has been released.
 -- Perform the reservation mutation first, then transition to TO_D. Unlike
 -- depot bypass, status 5 never exposes the train for another assignment
 -- before it physically arrives at its selected return depot.
 local ok,err=pcall(call,'remove_manifest_from_station_deliveries',cy.r_station_id,cy.manifest,-1)
 if not ok then return false,'Requester reservation cleanup failed: '..tostring(err) end
 local wrote_ok,wrote=pcall(call,'write_global',5,'trains',train.id,'status')
 if not wrote_ok or wrote~=true then
  Debug.note(train.id,'REQUESTER-HANDOFF-FAILED','Cybersyn reservation released but status write failed; manual recovery required')
  return false,'Requester reservation released but status update failed; manual recovery required'
 end
 pcall(clear_provider_outputs,station)
 -- Cybersyn completes these fields on normal STATUS_R departure.
 pcall(call,'write_global',nil,'trains',train.id,'p_station_id')
 pcall(call,'write_global',nil,'trains',train.id,'r_station_id')
 pcall(call,'write_global',nil,'trains',train.id,'manifest')
 pcall(call,'write_global',nil,'trains',train.id,'stuck_departure')
 local updated=call('get_train',train.id)
 if not updated or updated.status~=5 then
  return false,'Requester handoff status could not be verified'
 end
 Debug.note(train.id,'REQUESTER-HANDOFF',
  'Cybersyn 4->5 after unloading: return='..target.surface.name..'/'..target.backer_name..
  ' portal='..portal.backer_name)
 return true,'Completed Cybersyn requester departure to selected return depot'
end

function M.resolve_at_portal(train,source)
 local target=M.destination(train)
 if not valid(target) or target.surface.index==source.surface.index then return nil end
 local dest=Network.select_portal(target.surface,target,source.force,'arrival')
 local schedule=train.schedule
 local current=schedule and schedule.current or 1
 local records=schedule and schedule.records
 if not records or #records==0 then return nil end
 local cy=call('get_train',train.id)
 local stage=cy and stage_index(records,target,cy.status)
 if not stage then return nil end
 -- Preserve the actual active Cybersyn L/U/depot order across the clone.
 -- Factorio may otherwise advance to U as soon as the new train is automated.
 return {target_portal=dest,waiting_for_capacity=not dest,target_surface=target.surface,target_stop=target,
   station_name=target.backer_name,schedule_index=stage,
   expected_status=cy.status,expected_record=records[stage]}
end
return M
