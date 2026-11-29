local Wait = {}
local HOLD_TICKS = 4294967295

local function pending()
  storage.ipt = storage.ipt or {}
  storage.ipt.portal_waits = storage.ipt.portal_waits or {}
  return storage.ipt.portal_waits
end

local function our_hold(record)
  local conditions = record and record.wait_conditions
  return conditions and #conditions == 1 and conditions[1].type == "time"
    and conditions[1].ticks == HOLD_TICKS
end

function Wait.hold(train, portal)
  if not (train.valid and not train.manual_mode and train.speed == 0 and train.station == portal) then return end
  local schedule = train.schedule
  local record = schedule and schedule.records[schedule.current]
  if not record or record.station ~= portal.backer_name then return end
  local held = pending()
  if held[train.id] then return end
  held[train.id] = {train=train, portal=portal, index=schedule.current, conditions=record.wait_conditions}
  -- Transfer is driven by the script; prevent the one-tick portal order expiring
  -- while waiting for capacity. Restore its original conditions before cloning.
  record.wait_conditions = {{type="time", compare_type="and", ticks=HOLD_TICKS}}
  train.schedule = schedule
end

-- Restore the original wait on the destination schedule copy only. A train
-- still waiting for power or track clearance keeps its source hold throughout.
function Wait.restore_copy(train, schedule)
  local held = storage.ipt.portal_waits and storage.ipt.portal_waits[train.id]
  local order = held and schedule.records[held.index]
  if order and held.portal.valid and order.station == held.portal.backer_name and our_hold(order) then
    order.wait_conditions = held.conditions
  end
end

function Wait.release(train)
  local held = pending()
  local record = held[train.id]
  if not record then return end
  held[train.id] = nil
  local schedule = train.schedule
  local order = schedule and schedule.records[record.index]
  if record.portal.valid and order and order.station == record.portal.backer_name and our_hold(order) then
    order.wait_conditions = record.conditions
    train.schedule = schedule
  end
end

function Wait.refresh()
  for id, record in pairs(pending()) do
    local train = record.train
    if not train.valid then
      pending()[id] = nil
    elseif not record.portal.valid or train.manual_mode or train.station ~= record.portal then
      Wait.release(train)
    end
  end
end

return Wait
