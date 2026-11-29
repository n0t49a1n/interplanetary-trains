-- Rolling stock uses the driver seat, including wagons; passenger APIs are for cars.
local Riders = {}
local function character_of(occupant)
  if not (occupant and occupant.valid) then return nil end
  if occupant.object_name == "LuaPlayer" then return occupant.character end
  if occupant.type == "character" then return occupant end
end

function Riders.collect(carriages)
  local riders = {}
  for index, stock in ipairs(carriages) do
    local occupant = stock.get_driver()
    if occupant then
      local character = character_of(occupant)
      if not (character and character.valid) then
        return nil, "Unsupported occupant in carriage " .. index .. "."
      end
      riders[#riders + 1] = {character=character, source=stock, index=index}
    end
  end
  return riders
end

function Riders.restore(riders)
  for _, rider in ipairs(riders) do
    local character, source = rider.character, rider.source
    if character.valid and source.valid then
      pcall(function()
        character.driving = false
        if character.teleport(source.position, source.surface) then
          source.set_driver(character)
        end
      end)
    end
  end
end

function Riders.transfer(riders, clones)
  for _, rider in ipairs(riders) do
    local character, destination = rider.character, clones[rider.index]
    if not (character.valid and destination and destination.valid and rider.source.valid) then
      return false, "Rider or carriage became invalid during transfer."
    end
    local ok, err = pcall(function()
      rider.source.set_driver(nil)
      -- Move the physical character, including when its player is in remote view.
      if not character.teleport(destination.position, destination.surface) then
        error("Character teleport refused")
      end
      destination.set_driver(character)
      if character_of(destination.get_driver()) ~= character then
        error("Rider did not enter the destination carriage")
      end
    end)
    if not ok then return false, tostring(err) end
  end
  return true
end
return Riders
