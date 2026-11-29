local Power = {cost = require("scripts.portal-mode")().megajoules * 1000000}

function Power.ready(stop)
  local buffers = storage.ipt.power_buffers
  local buffer = buffers and buffers[stop.unit_number]
  return buffer and buffer.valid and buffer.energy >= Power.cost
end

function Power.buffer(stop)
  local buffers = storage.ipt.power_buffers
  if not buffers then buffers = {}; storage.ipt.power_buffers = buffers end
  local buffer = buffers[stop.unit_number]
  if not (buffer and buffer.valid) then
    buffer = stop.surface.create_entity{name="ipt-portal-charge", position=stop.position, force=stop.force}
    buffer.destructible = false
    buffer.energy = 0
    buffers[stop.unit_number] = buffer
    script.register_on_object_destroyed(stop)
  end
  return buffer
end

-- Placed interfaces keep their runtime capacity and flow limits across prototype changes.
function Power.refresh(stop)
  local buffers = storage.ipt.power_buffers
  local old = buffers and buffers[stop.unit_number]
  if not (old and old.valid) then return Power.buffer(stop) end
  if storage.ipt.buffer_cost == Power.cost and old.electric_buffer_size == Power.cost then return old end
  old.destroy()
  return Power.buffer(stop)
end

-- World-space offsets in tiles, measured from the stop centre to just below its base.
local offsets = {
  [defines.direction.north] = {x=0, y=1.10},
  [defines.direction.east]  = {x=-0.78, y=0.15},
  [defines.direction.south] = {x=0, y=0.55},
  [defines.direction.west]  = {x=0.78, y=1.32}
}

-- Opening offsets match the original station artwork, in 1/64-tile pixels.
local openings = {
  [defines.direction.north] = {name="north", x=-128, y=-48},
  [defines.direction.east] = {name="east", x=0, y=-158},
  [defines.direction.south] = {name="south", x=128, y=-100},
  [defines.direction.west] = {name="west", x=0, y=98}
}

local function endpoint(stop, x)
  local offset = offsets[stop.direction]
  return {entity=stop, offset={offset.x + x, offset.y}}
end

local function update_output(stop, level)
  local outputs = storage.ipt.charge_outputs or {}
  storage.ipt.charge_outputs = outputs
  local output = outputs[stop.unit_number]
  if not (output and output.entity.valid) then
    local entity = stop.surface.create_entity{name="ipt-portal-charge-output", position=stop.position, force=stop.force}
    if not entity then return end
    entity.destructible = false
    local ids = defines.wire_connector_id
    for _, id in ipairs({ids.circuit_red, ids.circuit_green}) do
      stop.get_wire_connector(id,true).connect_to(entity.get_wire_connector(id,true),false,defines.wire_origin.script)
    end
    output = {entity=entity}
    outputs[stop.unit_number] = output
  end
  if output.level ~= level then
    local behavior = output.entity.get_or_create_control_behavior()
    local section = behavior.get_section(1) or behavior.add_section()
    section.set_slot(1,{value={type="virtual",name="ipt-portal-power",quality="normal",comparator="="},min=level})
    output.level = level
  end
end

local function update_opening(stop, bar, level)
  local opening = bar.opening
  if not (opening and opening.valid) or bar.opening_direction ~= stop.direction then
    if opening and opening.valid then opening.destroy() end
    local layout = openings[stop.direction]
    opening = rendering.draw_animation{
      animation=stop.name.."-opening-"..layout.name, surface=stop.surface, render_layer="object",
      target={entity=stop, offset={layout.x/64,layout.y/64}}
    }
    bar.opening, bar.opening_direction = opening, stop.direction
    bar.opening_level = nil
  end
  if bar.opening_level ~= level then
    local opacity = level / 100
    opening.color = {r=opacity,g=opacity,b=opacity,a=opacity}
    opening.visible = level > 0
    bar.opening_level = level
  end
end

function Power.update_bars()
  local bars = storage.ipt.charge_bars or {}
  storage.ipt.charge_bars = bars
  for id, entry in pairs(storage.ipt.portals) do
    local stop = entry.entity
    local buffer = storage.ipt.power_buffers and storage.ipt.power_buffers[id]
    if stop.valid and buffer and buffer.valid then
      local bar = bars[id]
      if not bar then
        local function line(left, right, width, color)
          return rendering.draw_line{surface=stop.surface, forces={stop.force},
            from=endpoint(stop,left), to=endpoint(stop,right), width=width, color=color}
        end
        bar = {back=line(-0.77,0.77,6,{0.1,0.1,0.1}), fill=line(-0.72,0.72,3,{0.25,0.95,0.45})}
        bars[id] = bar
        bar.direction = stop.direction
      elseif bar.direction ~= stop.direction then
        bar.back.from = endpoint(stop,-0.77)
        bar.back.to = endpoint(stop,0.77)
        bar.fill.from = endpoint(stop,-0.72)
        bar.direction = stop.direction
        bar.color_level = nil
      end
      local level = math.floor(math.min(1,buffer.energy / Power.cost) * 100)
      update_output(stop,level)
      update_opening(stop,bar,level)
      if level ~= bar.color_level then
        bar.fill.color = {r=math.min(1,(100-level)/50), g=math.min(1,level/50), b=0.05}
        bar.fill.visible = level > 0
        bar.fill.to = endpoint(stop, -0.72 + 1.44 * level / 100)
        bar.color_level = level
      end
    end
  end
end

function Power.remove(id)
  local bars = storage.ipt and storage.ipt.charge_bars
  if bars then bars[id] = nil end
  local buffers = storage.ipt and storage.ipt.power_buffers
  local buffer = buffers and buffers[id]
  if buffer and buffer.valid then buffer.destroy() end
  if buffers then buffers[id] = nil end
  local outputs = storage.ipt and storage.ipt.charge_outputs
  local output = outputs and outputs[id]
  if output then
    if output.entity.valid then output.entity.destroy() end
    outputs[id] = nil
  end
end

return Power
