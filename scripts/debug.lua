local M={}
local Logging=require("scripts.logging")
local function state()
 return storage.ipt.debug
end
function M.init()
 -- Discard the obsolete in-save debug history, which no command reads.
 storage.ipt.debug={seen={},last_note={}}
end
function M.verbose() return Logging.debug_enabled() end
local function txt(v) if v==nil then return 'nil' end return tostring(v) end
local function yes(e) return e and e.valid end
local function event_level(event)
 if event:find('FAILED',1,true) then return 'error' end
 if event=='TRANSFER' then return 'info' end
 return 'debug'
end
local function push(id,event,detail,train)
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
 local level=event_level(event)
 Logging.file(level,line)
 if level=='debug' then Logging.chat('debug','[IPT DEBUG] '..line) end
end
function M.note(id,event,detail)
 if event_level(event)=='debug' and not M.verbose() then return end
 local d=state()
 -- Don't write unchanged WAIT/REPAIR-FAILED states every second for busy depots.
 if event=='REPAIR-FAILED' or event=='PORTAL-WAIT' then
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
 d.seen[old_id]=nil
 d.last_note[old_id..'/PORTAL-WAIT']=nil
 d.last_note[old_id..'/REPAIR-FAILED']=nil
 push(id,'TRANSFER','old='..old_id..' new='..id..' surface='..txt(destination),new_train)
end
local function summary(train)
 if not (train and train.valid) then return 'invalid train' end
 local sch=train.schedule
 local r=sch and sch.records and sch.records[sch.current or 1]
 local stock=train.front_stock
 local surface=yes(stock) and stock.surface.name or '?'
 local train_state=train.state
 if defines and defines.train_state and train_state==defines.train_state.no_path then train_state='no_path' end
 return 'surface='..surface..' manual='..txt(train.manual_mode)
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
return M
