-- Use the normal train-stop recipe after other mods have defined their costs.
if require("scripts.portal-mode")().name == "cheap" then
  for _,name in ipairs({"ipt-departure-portal", "ipt-arrival-portal"}) do
    local portal = data.raw.recipe[name]
    local recipe = table.deepcopy(data.raw.recipe["train-stop"])
    recipe.name = name
    recipe.enabled = false
    recipe.results = {{type="item", name=name, amount=1}}
    recipe.main_product = name
    recipe.icon = nil
    recipe.icons = portal.icons
    recipe.localised_name = {"recipe-name." .. name}
    recipe.localised_description = portal.localised_description
    data.raw.recipe[name] = recipe
  end
  local technology = data.raw.technology["ipt-planetary-portals"]
  technology.prerequisites = {"railway"}
  technology.unit = table.deepcopy(data.raw.technology["railway"].unit)
end
