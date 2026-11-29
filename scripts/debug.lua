-- IPT v0.5.6: diagnostic-only instrumentation, no changes to train routing.
-- All values stored in Factorio storage are serializable primitives/tables.
-- Output levels are configured independently for the log file and each player.
-- Persistent history is strictly bounded.
local M={}
local Logging=require("scripts.logging")
local status_name={[0]='Depot',[1]='To provider',[2]='At provider',[3]='To requester',
 [4]='At requester',[5]='To depot',[6]='To depot (bypass)',[7]='To refueler',[8]='At refueler'}
local function state()
 storage.ipt=storage.ipt or {}
 storage.ipt.debug=storage.ipt.debug or {links={}, history={}, last=nil, seen={}}
 local d=storage.ipt.debug
 d.links=d.links or {};d.history=d.history or {};d.seen=d.seen or {};d.last_note=d.last_note or {}
 return d
end
function M.init() state() end
function M.verbose() return Logging.debug_enabled() end
local function txt(v) if v==nil then return 'nil' end return tostring(v) end
local function yes(e) return e and e.valid end
local function label(e)
 if not yes(e) then return 'missing' end
 return (e.surface and e.surface.name or '?')..'/'..txt(e.backer_name or e.name)
end
local function remote_get(name,...)
 if not (remote and remote.interfaces and remote.interfaces.cybersyn and remote.interfaces.cybersyn[name]) then return nil,'interface absent' end
 local ok,result=pcall(remote.call,'cybersyn',name,...)
 if not ok then return nil,'remote error '..txt(result) end
 return result
end
local function event_level(event)
 if event:find('FAILED',1,true) then return 'error' end
 if event:find('WARNING',1,true) or event=='NO-PORTAL' or event=='ROUTE-UNREADY-BLOCKED' then return 'warning' end
 if event=='TRANSFER' then return 'info' end
 return 'debug'
end
local function push(id,event,detail,train)
 local d=state()
 local manager=game.train_manager
 local location=''
 if not train and manager and manager.get_train_by_id and type(id)=='number' then
  train=manager.get_train_by_id(id)
 end
 if yes(train) then
  local stock=train.front_stock
  if yes(stock) then
   local position=stock.position
   location=string.format(' surface=%s position=(%.1f,%.1f)',stock.surface.name,position.x,position.y)
  end
  if yes(train.station) then location=location..' station='..txt(train.station.backer_name) end
 end
 local line='tick='..txt(game.tick)..' id='..txt(id)..location..' '..event..(detail and (' '..txt(detail)) or '')
 d.history[#d.history+1]={tick=game.tick,id=id,event=event,line=line}
 if #d.history>120 then table.remove(d.history,1) end
 local level=event_level(event)
 Logging.file(level,line)
 if level=='debug' then Logging.chat('debug','[IPT DEBUG] '..line) end
end
function M.note(id,event,detail)
 if event_level(event)=='debug' and not M.verbose() then return end
 local d=state()
 -- Don't write unchanged WAIT/REPAIR-FAILED states every second for busy depots.
 if event=='PROVIDER-WAIT' or event=='REPAIR-FAILED' or event=='NO-PORTAL' or event=='PORTAL-WAIT' then
  local k=tostring(id)..'/'..event
  local last=d.last_note[k]
  if last and last.detail==detail and (game.tick-last.tick)<600 then return end
  d.last_note[k]={tick=game.tick,detail=detail}
 end
 push(id,event,detail)
end
function M.link(old_id,new_train,destination)
 if not (new_train and new_train.valid) then return end
 local d=state()
 local id=new_train.id
 d.links[old_id]={new_id=id,tick=game.tick,surface=destination or '?'}
 d.last={old_id=old_id,new_id=id,tick=game.tick}
 local ids={}
 for key in pairs(d.links) do ids[#ids+1]=key end
 if #ids>90 then
  table.sort(ids,function(a,b)
   local x,y=d.links[a],d.links[b]
   return x.tick==y.tick and a<b or x.tick<y.tick
  end)
  for i=1,#ids-80 do d.links[ids[i]]=nil end
 end
 local rec,err=remote_get('get_train',id)
 push(id,'TRANSFER','old='..old_id..' new='..id..' surface='..txt(destination)
  ..' Cybersyn_new='..(rec and ('YES status='..txt(rec.status)) or ('NO '..txt(err))),new_train)
end
function M.follow(id)
 local d=state()
 local visited={}
 local chain={id}
 local curr=id
 for i=1,12 do
  local link=d.links[curr]
  if not link or visited[curr] then break end
  visited[curr]=true
  curr=link.new_id
  chain[#chain+1]=curr
 end
 return curr,chain
end
local function lookup(id)
 local rec=remote_get('get_train',id)
 if rec and yes(rec.entity) then return rec.entity,rec end
 return nil,rec
end
local function cond_string(c)
 if not c then return '?' end
 local parts={txt(c.type)}
 if c.condition then
  local x=c.condition
  if x.first_signal then parts[#parts+1]=txt(x.first_signal.name) end
  if x.constant~=nil then parts[#parts+1]='qty='..txt(x.constant) end
 end
 if c.ticks then parts[#parts+1]='ticks='..txt(c.ticks) end
 return table.concat(parts,':')
end
local function summary(train)
 if not (train and train.valid) then return 'invalid train' end
 local sch=train.schedule
 local r=sch and sch.records and sch.records[sch.current or 1]
 local stock=train.front_stock
 local surface=yes(stock) and stock.surface.name or '?'
 local rec=remote_get('get_train',train.id)
 local status=rec and (txt(rec.status)..'/'..txt(status_name[rec.status])) or 'MISSING'
 local train_state=train.state
 if defines and defines.train_state and train_state==defines.train_state.no_path then train_state='no_path' end
 return 'surface='..surface..' cy='..status..' manual='..txt(train.manual_mode)
  ..' state='..txt(train_state)..' current='..txt(sch and sch.current)
  ..'/'..txt(sch and sch.records and #sch.records)
  ..' active='..txt(r and (r.station or (r.rail and 'rail') or 'other'))
end
function M.observe(train,why,extra)
 if not M.verbose() or not (train and train.valid) then return end
 local d=state();local id=train.id
 local line=summary(train)..' '..txt(why)..' '..txt(extra)
 if d.seen[id]~=line then
  d.seen[id]=line
  push(id,'STATE',line,train)
 end
end
local function station_by_status(rec,status)
 if not rec then return nil end
 local id
 if status==1 or status==2 then id=rec.p_station_id
 elseif status==3 or status==4 then id=rec.r_station_id
 elseif status==0 or status==5 or status==6 then id=rec.depot_id end
 if not id then return nil end
 local v=remote_get((status==0 or status==5 or status==6) and 'get_depot' or 'get_station',id)
 return v and v.entity_stop or nil
end
local function portal_lines(lines,stock)
 if not yes(stock) then return end
 local values={}
 for _,entry in pairs(storage.ipt.portals or {}) do
  local e=entry.entity
  if yes(e) and e.force==stock.force then
   local dx,dy=e.position.x-stock.position.x,e.position.y-stock.position.y
   local distance=math.floor(math.sqrt(dx*dx+dy*dy)+0.5)
   values[#values+1]={id=e.unit_number,text=label(e)..' rail='..txt(yes(e.connected_rail))..' distance='..distance}
  end
 end
 table.sort(values,function(a,b) return a.id<b.id end)
 for i=1,math.min(#values,15) do lines[#lines+1]='Portal '..values[i].text end
 if #values>15 then lines[#lines+1]='... '..(#values-15)..' other portals omitted' end
end
function M.report(request_id)
 local d=state()
 local id,chain=M.follow(request_id)
 local lines={'[IPT DEBUG] requested='..txt(request_id)..' current='..txt(id)
  ..' ID-chain='..table.concat(chain,' -> ')}
 local train,rec=lookup(id)
 if not train then
  lines[#lines+1]='No registered Cybersyn train at current ID. This does not prove the physical train is missing.'
  local old_train=remote_get('get_train',request_id)
  lines[#lines+1]='Cybersyn old='..(old_train and 'registered' or 'missing')
 else
  lines[#lines+1]='TRAIN '..id..' '..summary(train)
  lines[#lines+1]='Cybersyn record=YES status='..txt(rec.status)..' ('..txt(status_name[rec.status])..')'
    ..' p_id='..txt(rec.p_station_id)..' r_id='..txt(rec.r_station_id)
    ..' depot_id='..txt(rec.depot_id)
    ..' transfer_flag='..txt(rec.se_is_being_teleported)
  lines[#lines+1]='Provider='..label(station_by_status(rec,1))
    ..' Requester='..label(station_by_status(rec,3))
    ..' Depot='..label(station_by_status(rec,5))
  local stock=train.front_stock
  if yes(stock) then
   lines[#lines+1]='POSITION '..stock.surface.name..' ('..math.floor(stock.position.x)..','..math.floor(stock.position.y)..') '
    ..' at_station='..label(train.station)..' speed='..txt(train.speed)
  end
  local items=0;local fluids={}
  local ok,count=pcall(function() return train.get_item_count() end)
  if ok then items=count end
  local ok2,contents=pcall(function() return train.get_fluid_contents() end)
  if ok2 and contents then
   local names={} for name in pairs(contents) do names[#names+1]=name end
   table.sort(names)
   for _,name in ipairs(names) do fluids[#fluids+1]=name..'='..math.floor(contents[name]) end
  end
  lines[#lines+1]='CARGO items='..txt(items)..' fluids='..table.concat(fluids,',')
  if rec then
    lines[#lines+1]='CYBERSYN stuck_departure='..txt(rec.stuck_departure)
      ..' transfer_flag='..txt(rec.se_is_being_teleported)
  end
  local sch=train.schedule
  if sch and sch.records then
   lines[#lines+1]='SCHEDULE current='..txt(sch.current)..' total='..#sch.records
   for n,r in ipairs(sch.records) do
    local ident=r.station or (r.rail and ('rail '..label(r.rail))) or 'unknown'
    local cc={}
    for _,c in ipairs(r.wait_conditions or {}) do cc[#cc+1]=cond_string(c) end
    lines[#lines+1]=(n==(sch.current or 0) and '> ' or '  ')..n..'. '..txt(ident)
      ..' temp='..txt(r.temporary)..' waits='..table.concat(cc,'+')
   end
  end
  portal_lines(lines,stock)
 end
 local recent={}
 for i=#d.history,1,-1 do
  local h=d.history[i]
  local matched=h.id==request_id or h.id==id
  if not matched then for _,past in ipairs(chain) do if h.id==past then matched=true;break end end end
  if matched then recent[#recent+1]=h.line end
  if #recent>=12 then break end
 end
 if #recent>0 then
  lines[#lines+1]='RECENT EVENTS (newest first)'
  for _,h in ipairs(recent) do lines[#lines+1]=h end
 end
 return lines
end
function M.last_id()
 local d=state()
 return d.last and d.last.old_id
end
function M.recent()
 local d=state();local out={}
 for i=#d.history,math.max(1,#d.history-15),-1 do out[#out+1]=d.history[i].line end
 return out
end
return M
