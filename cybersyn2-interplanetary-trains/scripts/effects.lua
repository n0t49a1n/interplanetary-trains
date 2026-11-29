local Effects = {}
local speed = 0.55 -- tiles per tick
local fade_ticks = 8
local glow = {r=1, g=0.65, b=0.35}

function Effects.capture(carriages)
  local segments = {}
  for i, car in ipairs(carriages) do
    segments[i] = {position=car.position, orientation=car.orientation, type=car.type}
  end
  return segments
end

local function distance(a, b)
  return math.sqrt((a.x-b.x)^2 + (a.y-b.y)^2)
end

local function bubble(portal, target)
  rendering.draw_animation{
    animation="ipt-portal-activation", target=target, surface=portal.surface,
    time_to_live=28, render_layer="light-effect", animation_speed=1
  }
end

local function queue(portal, segments, arriving)
  if not (portal.valid and segments and segments[1]) then return end
  local rail = portal.connected_rail
  local anchor = rail and rail.valid and rail.position or portal.position
  local count = #segments
  local reverse = distance(anchor,segments[count].position) < distance(anchor,segments[1].position)
  local ordered = {}
  for i=1,count do
    local segment = segments[reverse and count+1-i or i]
    segment.distance = i == 1 and 0
      or ordered[i-1].distance + distance(ordered[i-1].position,segment.position)
    ordered[i] = segment
  end
  storage.ipt.transfer_effects = storage.ipt.transfer_effects or {}
  local effect = {portal=portal, segments=ordered, start=game.tick, arriving=arriving, next_ring=1}
  storage.ipt.transfer_effects[#storage.ipt.transfer_effects+1] = effect
  portal.surface.play_sound{path="ipt-portal-transfer",position=portal.position,volume_modifier=0.65}
  return effect
end

local function draw_carriage(effect, segment, position, tint, ttl)
  local angle = math.floor(segment.orientation*32+0.5)%32
  local sprite = "ipt-transfer-"..segment.type.."-"..angle
  if helpers.is_valid_sprite_path(sprite) then
    return rendering.draw_sprite{
      sprite=sprite, target=position, surface=effect.portal.surface,
      tint=tint, time_to_live=ttl, render_layer="object"
    }
  end
end

local function advance(effect, tick)
  local portal, segments = effect.portal, effect.segments
  if not portal.valid then return true end
  local elapsed = tick-effect.start
  local travelled = elapsed*speed
  if effect.preview then
    for _, segment in ipairs(segments) do
      if segment.sprite and segment.sprite.valid then segment.sprite.destroy() end
    end
    return true
  end
  local head = segments[1].position
  -- The rings light up in consist order. At arrival each ring follows its real carriage.
  while segments[effect.next_ring] and segments[effect.next_ring].distance <= travelled do
    local segment = segments[effect.next_ring]
    if effect.arriving then
      if segment.entity.valid and segment.entity.surface == portal.surface then
        bubble(portal, segment.entity)
      end
    else
      bubble(portal, head)
    end
    effect.next_ring = effect.next_ring + 1
  end
  if effect.arriving then return effect.next_ring > #segments end

  local edge = 1
  for _, segment in ipairs(segments) do
    local sprite = segment.sprite
    if sprite and sprite.valid then
      local left = segment.distance-travelled
      if left <= -fade_ticks*speed then
        sprite.destroy()
      elseif left <= 0 then
        sprite.target = head
        local alpha = 1 + left/(fade_ticks*speed)
        sprite.color = {r=glow.r*alpha,g=glow.g*alpha,b=glow.b*alpha,a=alpha}
      else
        while segments[edge+1].distance < left do edge = edge+1 end
        local a, b = segments[edge], segments[edge+1]
        local fraction = (left-a.distance)/(b.distance-a.distance)
        sprite.target = {x=a.position.x+(b.position.x-a.position.x)*fraction,
                         y=a.position.y+(b.position.y-a.position.y)*fraction}
      end
    end
  end
  return travelled >= segments[#segments].distance + fade_ticks*speed
end

function Effects.trigger(portal, segments)
  local effect = queue(portal, segments, false)
  if not effect then return end
  local ttl = math.ceil(effect.segments[#segments].distance/speed)+fade_ticks+2
  for _, segment in ipairs(effect.segments) do
    segment.sprite = draw_carriage(effect, segment, segment.position, glow, ttl)
  end
  advance(effect, game.tick)
end

function Effects.arrival(portal, train)
  local carriages = train.carriages
  local segments = Effects.capture(carriages)
  for i, carriage in ipairs(carriages) do segments[i].entity = carriage end
  local effect = queue(portal, segments, true)
  if effect then advance(effect, game.tick) end
end

function Effects.update(tick)
  local active = storage.ipt and storage.ipt.transfer_effects
  if not active then return end
  for i=#active,1,-1 do
    local ok, done = pcall(advance, active[i], tick)
    if not ok or done then
      active[i] = active[#active]
      active[#active] = nil
    end
  end
  if #active == 0 then storage.ipt.transfer_effects = nil end
end

return Effects
