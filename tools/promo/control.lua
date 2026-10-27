-- Takes mod portal screenshots of junctions of a loaded save (a copy):
-- the save's own signals, the planner's preview with its window, and the
-- result after an instant build. Run by tools/promo_shots.sh.
local SCENES = {
  { name = "lake-junction", x = -634, y = -228, half = 34, zoom = 0.9 },
  { name = "copper-smelter", x = -190, y = -250, half = 45, zoom = 0.75 },
}
local RES = { 1920, 1080 }

local function shot(player, scene, label, gui)
  game.take_screenshot { player = player, position = { scene.x, scene.y }, zoom = scene.zoom, resolution = RES,
    show_gui = gui, daytime = 0, anti_alias = true, path = "atm-promo/" .. scene.name .. "-" .. label .. ".png" }
end

local function area(scene)
  return { left_top = { x = scene.x - scene.half, y = scene.y - scene.half },
    right_bottom = { x = scene.x + scene.half, y = scene.y + scene.half } }
end

-- One step per listed tick (counted from load); planning runs in between.
local steps = {}
local function at(tick, fn) steps[tick] = fn end
local T = 30
for _, scene in ipairs(SCENES) do
  at(T, function(p)
    -- Rail blocks shown; the screenshot is centred on the junction, the
    -- player stays where they are (no remote view panels in the shot).
    p.game_view_settings.show_rail_block_visualisation = true
    p.game_view_settings.show_research_info = false
    p.game_view_settings.show_minimap = false
    p.game_view_settings.show_side_menu = false
  end)
  at(T + 20, function(p) shot(p, scene, "1-before", false) end)
  at(T + 30, function(p) remote.call("auto-train-manager-ui", "select_area", p.index, area(scene)) end)
  -- Late enough for pop-ups (achievements, hints) to have faded.
  at(T + 900, function(p) shot(p, scene, "2-preview", true) end)
  at(T + 910, function(p)
    rendering.clear("auto-train-manager") -- the preview overlay
    for _, child in ipairs(p.gui.screen.children) do
      if child.name:find("^atm%-") then child.destroy() end
    end
    local plan = remote.call("auto-train-manager", "plan", p.surface.index, p.force.name, area(scene))
    remote.call("auto-train-manager", "execute", nil, plan, { instant = true })
  end)
  at(T + 930, function(p) shot(p, scene, "3-after", false) end)
  T = T + 960
end
at(T, function() helpers.write_file("atm-promo/done.txt", "ok") end)

local n = 0
script.on_event(defines.events.on_tick, function()
  n = n + 1
  local p = game.get_player(1)
  if p and steps[n] then
    local ok, err = pcall(steps[n], p)
    if not ok then print("ATM-PROMO error at " .. n .. ": " .. tostring(err)) end
  end
end)
