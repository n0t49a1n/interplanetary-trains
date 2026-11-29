local cybersyn = data.raw["mod-data"]["cybersyn2"].data
local interface = "cybersyn2-interplanetary-trains"
cybersyn.route_plugins[interface] = {
  reachable_callback = {interface, "veto"},
  route_callback = {interface, "route"}
}
table.insert(cybersyn.node_topology_plugins, {interface, "node_topology"})
table.insert(cybersyn.vehicle_topology_plugins, {interface, "vehicle_topology"})

local PortalColors = require("scripts.portal-colors")
local mode = require("scripts.portal-mode")()
local portal_prerequisite = "space-science-pack"
if mods["space-exploration"] then
  portal_prerequisite = "se-teleportation"
elseif mods["space-age"] then
  portal_prerequisite = "space-platform-thruster"
end
local base = data.raw["train-stop"]["train-stop"]

local function portal_icons()
  return {{icon = "__base__/graphics/icons/train-stop.png", icon_size = 64, scale = 0.5}}
end

local base_graphics = "__base__/graphics/entity/train-stop/"
local shared_graphics = "__cybersyn2-interplanetary-trains__/graphics/entity/portal/"
local function use_portal_graphics(layer)
  for key, value in pairs(layer) do
    if type(value) == "table" then
      use_portal_graphics(value)
    elseif key == "filename" and value:sub(1, #base_graphics) == base_graphics then
      layer[key] = shared_graphics .. value:sub(#base_graphics + 1)
    end
  end
end

local function animate_body(sprites, directory, filename)
  for row, direction in ipairs({"north", "east", "south", "west"}) do
    for _, layer in ipairs(sprites[direction].layers) do
      if layer.filename == directory .. filename then
        layer.x = 0
        layer.y = (row - 1) * layer.height
        layer.frame_count = 8
        layer.line_length = 8
      else
        layer.repeat_count = 8
      end
    end
  end
end

local function portal_stop(name, item, map_color)
  local p = table.deepcopy(base)
  local directory = "__cybersyn2-interplanetary-trains__/graphics/entity/" .. name .. "/"
  use_portal_graphics(p)
  animate_body(p.animations, shared_graphics, "train-stop-bottom.png")
  animate_body(p.top_animations, shared_graphics, "train-stop-top.png")
  for row, direction in ipairs({"north", "east", "south", "west"}) do
    data:extend({{
      type = "animation", name = name .. "-opening-" .. direction,
      filename = directory .. "train-stop-middle.png",
      width = 224, height = 320, y = (row-1)*320,
      frame_count = 8, line_length = 8, scale = 0.5, animation_speed = 0.1,
      draw_as_glow = true
    }})
  end
  p.animation_ticks_per_frame = 10
  p.name = name
  p.localised_name = {"entity-name." .. name}
  p.localised_description = {"entity-description." .. name, tostring(mode.megajoules), tostring(mode.megawatts)}
  p.minable = {mining_time = 0.5, result = item}
  p.placeable_by = {item = item, count = 1}
  p.map_color = map_color
  p.color = PortalColors[name]
  p.icon = nil
  p.icons = portal_icons()
  return p
end

local empty = {filename="__core__/graphics/empty.png", width=1, height=1}
local invisible = {north=empty, east=empty, south=empty, west=empty}
local depot_proxy = table.deepcopy(base)
depot_proxy.name = "ipt-depot-proxy"
depot_proxy.flags = {"not-on-map", "not-blueprintable", "not-deconstructable", "not-selectable-in-game", "hide-alt-info"}
depot_proxy.hidden = true
depot_proxy.selectable_in_game = false
depot_proxy.collision_mask = {layers = {}}
depot_proxy.minable = nil
depot_proxy.animations = invisible
depot_proxy.top_animations = invisible
depot_proxy.rail_overlay_animations = nil
depot_proxy.light1 = nil
depot_proxy.light2 = nil
data:extend({depot_proxy})

local circuit_point = {wire={red={0,0},green={0,0}}, shadow={red={0,0},green={0,0}}}
data:extend({
  {
    type="constant-combinator", name="ipt-portal-charge-output",
    icon="__base__/graphics/icons/battery.png",
    flags={"placeable-off-grid", "not-on-map", "not-blueprintable", "not-deconstructable",
      "not-selectable-in-game", "not-flammable", "hide-alt-info"},
    hidden=true, selectable_in_game=false, collision_mask={layers={}},
    sprites={north=empty,east=empty,south=empty,west=empty},
    activity_led_sprites={north=empty,east=empty,south=empty,west=empty},
    activity_led_light_offsets={{0,0},{0,0},{0,0},{0,0}},
    circuit_wire_connection_points={circuit_point,circuit_point,circuit_point,circuit_point},
    draw_circuit_wires=false, circuit_wire_max_distance=9
  },
  {
    type="virtual-signal", name="ipt-portal-power", icon="__base__/graphics/icons/battery.png",
    subgroup="virtual-signal-special", order="z[ipt-portal-power]"
  }
})

data:extend({{
  type = "electric-energy-interface", name = "ipt-portal-charge",
  icon = "__base__/graphics/icons/train-stop.png", icon_size = 64,
  flags = {"placeable-off-grid", "not-on-map", "not-blueprintable", "not-deconstructable",
    "not-selectable-in-game", "not-flammable", "not-upgradable"},
  hidden = true, selectable_in_game = false,
  collision_mask = {layers = {}},
  energy_source = {type = "electric", usage_priority = "secondary-input", buffer_capacity = mode.megajoules .. "MJ",
    input_flow_limit = mode.megawatts .. "MW", output_flow_limit = "0W", drain = "0W"},
  energy_usage = "0W", energy_production = "0W"
}})

local function portal_item(name, order)
  return {
    type = "item", name = name, localised_name = {"item-name." .. name},
    icons = portal_icons(),
    subgroup = "transport", order = order,
    place_result = name, stack_size = 10
  }
end

local function portal_recipe(name)
  local ingredients = {
    {type = "item", name = "processing-unit", amount = 50},
    {type = "item", name = "train-stop", amount = 1}
  }
  if mods["space-exploration"] then
    ingredients[#ingredients + 1] = {type = "item", name = "se-quantum-processor", amount = 5}
  end
  if mode.name == "expensive" then
    for _, ingredient in ipairs(ingredients) do ingredient.amount = ingredient.amount * 2 end
  end
  return {
    type = "recipe", name = name, enabled = false,
    icons = portal_icons(),
    ingredients = ingredients,
    results = {{type = "item", name = name, amount = 1}}
  }
end

data:extend({
  portal_stop("ipt-departure-portal", "ipt-departure-portal", {r = 0.95, g = 0.48, b = 0.14}),
  portal_stop("ipt-arrival-portal", "ipt-arrival-portal", {r = 0.10, g = 0.80, b = 0.68}),
  portal_item("ipt-departure-portal", "z[ipt-departure]"),
  portal_item("ipt-arrival-portal", "z[ipt-arrival]"),
  portal_recipe("ipt-departure-portal"),
  portal_recipe("ipt-arrival-portal"),
  {
    type = "technology", name = "ipt-planetary-portals",
    icon = "__cybersyn2-interplanetary-trains__/graphics/technology/interplanetary-portals.png", icon_size = 256,
    prerequisites = {"railway", portal_prerequisite},
    unit = {count = 500,
      ingredients = {
        {"automation-science-pack", 1},
        {"logistic-science-pack", 1},
        {"chemical-science-pack", 1},
        {"production-science-pack", 1},
        {"utility-science-pack", 1},
        {"space-science-pack", 1}
      }, time = 30},
    effects = {
      {type = "unlock-recipe", recipe = "ipt-departure-portal"},
      {type = "unlock-recipe", recipe = "ipt-arrival-portal"}
    }
  }
})


-- Sample the base-game carriage bodies for the moving departure silhouettes.
for _, stock in ipairs({"locomotive", "cargo-wagon", "fluid-wagon", "artillery-wagon"}) do
  local prototype = data.raw[stock] and data.raw[stock][stock]
  local rotated = prototype and prototype.pictures and prototype.pictures.rotated
  local body = rotated and (rotated.layers and rotated.layers[1] or rotated)
  if body and body.filenames and body.lines_per_file and body.line_length then
    local sprites = {}
    for direction=0,31 do
      local frame = math.floor(direction * (body.back_equals_front and 2 or 1) * body.direction_count / 32)
        % body.direction_count
      local row = math.floor(frame / body.line_length)
      local filename = body.filenames[math.floor(row / body.lines_per_file) + 1]
      if filename then
        sprites[#sprites+1] = {
          type="sprite", name="ipt-transfer-"..stock.."-"..direction, filename=filename,
          width=body.width, height=body.height, scale=body.scale, shift=body.shift,
          x=frame % body.line_length * body.width, y=row % body.lines_per_file * body.height
        }
      end
    end
    data:extend(sprites)
  end
end

-- Short-lived visual and audio cues for completed cross-surface transfers.
data:extend({{
  type = "animation", name = "ipt-portal-activation",
  filename = "__cybersyn2-interplanetary-trains__/graphics/effects/portal-activation.png",
  width = 192, height = 192, frame_count = 16, line_length = 4,
  animation_speed = 0.55, scale = 0.65, blend_mode = "additive"
}})

data:extend({
  {
    type = "sound", name = "ipt-portal-transfer",
    filename = "__cybersyn2-interplanetary-trains__/sounds/portal-activation.ogg",
    volume = 0.7
  }
})
