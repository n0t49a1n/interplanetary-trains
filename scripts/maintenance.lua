local Maintenance = {}
local queue, cursor, batch_size = {}, 1, 1

function Maintenance.start(tracked)
  queue = {}
  for id, record in pairs(tracked) do
    if type(id)=="number" and record and record.entity and record.status
      and record.status>=1 and record.status<=7 then
      queue[#queue+1] = {id=id, train=record.entity}
    end
  end
  table.sort(queue, function(a,b) return a.id<b.id end)
  cursor, batch_size = 1, math.max(1, math.ceil(#queue/6))
end

function Maintenance.step(repair)
  local processed=0
  local last=math.min(#queue, cursor+batch_size-1)
  for i=cursor,last do
    local entry=queue[i]
    if entry.train.valid then repair(entry.id,entry.train); processed=processed+1 end
  end
  cursor=last+1
  return processed
end

return Maintenance
