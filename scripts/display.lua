-- Factorio's linked [item=...] and [virtual-signal=...] chat tags show
-- clickable text.  In IPT output, render icons as *sprites* instead.
-- This is presentation-only: NEVER rewrite train stop names or schedules.
local Display = {}
local sprite_types = {
  ["item"] = true, ["fluid"] = true, ["virtual-signal"] = true,
  ["entity"] = true, ["recipe"] = true, ["technology"] = true,
  ["equipment"] = true, ["tile"] = true,
}
function Display.icons_only(value)
  -- string.gsub returns TWO values (replacement text and match count).
  -- Return only the text: game.print(message, print_settings) interprets
  -- the second numeric value as print_settings and crashes in Factorio 2.1.
  local formatted = tostring(value):gsub("%[([%w%-]+)=([^%]]+)%]", function(kind, raw)
    if not sprite_types[kind] then return "[" .. kind .. "=" .. raw .. "]" end
    local name = raw:match("^([^,]+)")
    if not name or name == "" then return "[" .. kind .. "=" .. raw .. "]" end
    return "[img=" .. kind .. "." .. name .. "]"
  end)
  return formatted
end
return Display
