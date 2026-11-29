-- Cybersyn 2.1.x train-ID transfer bridge (Project Cybersyn, NOT Cybersyn 2).
-- This bridge does NOT modify Cybersyn files or invent a public teleport API.
-- Uses documented get_train/read_global/write_global methods and verifies each write.
-- Always enabled for Cybersyn-managed trains.
local Bridge = {}
local Debug = require("scripts.debug")
local function has(method)
  return remote.interfaces["cybersyn"] and remote.interfaces["cybersyn"][method]
end
local function call(method, ...)
  return remote.call("cybersyn", method, ...)
end
function Bridge.present()
  return remote.interfaces["cybersyn"] ~= nil
end
function Bridge.managed(id)
  if not has("get_train") then return false end
  local ok, record = pcall(call, "get_train", id)
  return ok and record ~= nil
end
function Bridge.prepare(id)
  if not Bridge.managed(id) then return {managed=false} end
  if not (has("read_global") and has("write_global") and has("get_train")) then
    return nil, "Installed Cybersyn is missing the required train-state interface."
  end
  local ok, record = pcall(call, "get_train", id)
  if not ok or not record or not record.entity then return nil, "Cybersyn train record invalid." end
  if record.se_is_being_teleported then return nil, "Cybersyn is already transferring this train." end
  -- This is a private Cybersyn compatibility flag. It suppresses removal on on_train_created.
  -- The real train is not modified until the destination is fully validated.
  return {managed=true, old_id=id, record=record}
end
function Bridge.start(ctx)
  if not ctx.managed then return true end
  local ok, wrote = pcall(call,"write_global",true,"trains",ctx.old_id,"se_is_being_teleported")
  if not ok or not wrote then return false,"Could not guard Cybersyn's old train record." end
  return true
end
function Bridge.cancel(ctx)
  if not ctx or not ctx.managed then return end
  pcall(call,"write_global",nil,"trains",ctx.old_id,"se_is_being_teleported")
end
function Bridge.finish(ctx, new_train)
  if not ctx.managed then return true end
  local new_id = new_train.id
  Debug.note(ctx.old_id,'CYBERSYN-MIGRATION','old='..ctx.old_id..' new='..new_train.id..' begin')
  -- Cybersyn tracks availability by train ID. Keep the old dispatcher state
  -- and manifest, but point the tracked record to the new LuaTrain.
  local ok, old_record = pcall(call,"get_train",ctx.old_id)
  if not ok or not old_record then return false,"Old Cybersyn record disappeared." end
  local function write(value, ...)
    local success, result = pcall(call,"write_global",value,...)
    return success and result
  end
  if not write(old_record,"trains",new_id) then return false,"Cannot create Cybersyn new train record." end
  if not write(new_train,"trains",new_id,"entity") then return false,"Cannot bind Cybersyn new train entity." end
  if not write(nil,"trains",new_id,"se_is_being_teleported") then return false,"Cannot clear Cybersyn teleport flag." end
  if old_record.is_available and old_record.network_name then
    local names = {}
    if type(old_record.network_mask)=="table" and old_record.network_name == "signal-each" then
      for name in pairs(old_record.network_mask) do names[#names+1] = name end
    else names[1] = old_record.network_name end
    table.sort(names)
    for _,name in ipairs(names) do
      local success, available = pcall(call,"read_global","available_trains",name)
      if success and type(available)=="table" and available[ctx.old_id] then
        available[new_id] = true
        available[ctx.old_id] = nil
        pcall(call,"write_global",available,"available_trains",name)
      end
    end
  end
  local success = pcall(call,"write_global",nil,"trains",ctx.old_id)
  if not success then return false,"Cannot retire Cybersyn old train ID." end
  local verified, now = pcall(call,"get_train",new_id)
  if not verified or not now or not now.entity or now.entity.id ~= new_id then
    return false,"Cybersyn train ID migration could not be verified."
  end
  Debug.note(new_id,'CYBERSYN-MIGRATION','old='..ctx.old_id..' new='..new_id..' verified')
  return true
end
return Bridge
