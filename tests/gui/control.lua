-- Drives the plan window's taken-spot controls in a real game (a player is
-- needed for the GUI): "Ask me", next, tick one spot, Confirm. Used by
-- tests/gui.sh. Results go to script-output/atm-gui/result.txt, with
-- screenshots of the window.
local DIR = "atm-gui/"
local UI = "auto-train-manager-ui"
local FRAME = "atm-preview-frame"

local lines = {}
local function log(...)
  local parts = { ... }
  for i = 1, #parts do parts[i] = tostring(parts[i]) end
  lines[#lines + 1] = table.concat(parts, " ")
end
local function check(cond, msg) if not cond then error(msg, 2) end end

local function find(element, name)
  if element.name == name then return element end
  for _, child in ipairs(element.children) do
    local found = find(child, name)
    if found then return found end
  end
end

local function shot(player, name)
  game.take_screenshot { player = player, path = DIR .. name .. ".png", show_gui = true,
    resolution = { 1600, 900 }, zoom = 0.6, daytime = 0 }
end

local function finish(ok, err)
  log(ok and "RESULT PASS" or ("RESULT FAIL " .. tostring(err)))
  helpers.write_file(DIR .. "result.txt", table.concat(lines, "\n") .. "\n")
  helpers.write_file(DIR .. "done.txt", "done\n")
end

-- A north-bound straight line with a pole on every signal spot past its
-- first rails: no joint there has a free spot, so in "ask" mode every
-- signal there is a row of the window.
local function build(player)
  local s = player.surface
  local tiles = {}
  for x = -20, 30 do for y = -140, 10 do tiles[#tiles + 1] = { name = "lab-dark-1", position = { x, y } } end end
  s.set_tiles(tiles)
  for _, e in ipairs(s.find_entities({ { -20, -140 }, { 30, 10 } })) do
    if e.type ~= "character" then e.destroy() end
  end
  local rails = {}
  for k = 1, 60 do
    rails[k] = s.create_entity { name = "straight-rail", position = { 1, -2 * k + 1 }, direction = 0, force = player.force }
  end
  local loc = rails[1].get_rail_end(defines.rail_direction.front).out_signal_location
  s.create_entity { name = "rail-signal", position = loc.position, direction = loc.direction, force = player.force }
  local area = { left_top = { x = -5, y = -118 }, right_bottom = { x = 5, y = 2 } }
  for k = 5, 55 do
    for _, e in ipairs({ defines.rail_direction.front, defines.rail_direction.back }) do
      local re = rails[k].get_rail_end(e)
      for _, l in ipairs({ re.out_signal_location, re.in_signal_location }) do
        if s.can_place_entity { name = "small-electric-pole", position = l.position, force = player.force } then
          s.create_entity { name = "small-electric-pole", position = l.position, force = player.force }
        end
      end
    end
  end
  player.teleport({ 12, -60 })
  return area
end

local state = { step = "start" }
local STEPS = {}

STEPS.start = function(player)
  -- A new map opens with the crash-site intro, during which remote view
  -- (the window's Show button) cannot start.
  if player.controller_type == defines.controllers.cutscene then player.exit_cutscene() end
  state.area = build(player)
  remote.call(UI, "select_area", player.index, state.area)
  return "move_window"
end

local function window(player) return player.gui.screen[FRAME] end

-- Screenshots show the end of the tick: each step that takes one changes
-- nothing after it, and the next step acts on a later tick.
STEPS.move_window = function(player)
  if not window(player) then return end
  check(find(window(player), "atm-taken-policy"), "no taken-spot drop-down")
  check(not find(window(player), "atm-taken-pick-1"), "move mode must not list taken spots")
  shot(player, "1-move")
  return "choose_ask"
end

STEPS.choose_ask = function(player)
  check(remote.call(UI, "press", player.index, "atm-taken-policy", 2), "drop-down not found")
  check(not window(player), "changing the choice should plan again")
  return "ask_window"
end

STEPS.ask_window = function(player)
  if not window(player) then return end
  local w = window(player)
  local rows = 0
  while find(w, "atm-taken-pick-" .. (rows + 1)) do rows = rows + 1 end
  log("ask rows", rows)
  check(rows >= 2, "ask mode should list the taken spots, got " .. rows)
  check(find(w, "atm-taken-camera"), "no camera")
  shot(player, "2-ask")
  return "ask_next"
end

STEPS.ask_next = function(player)
  local before = find(window(player), "atm-taken-camera").position
  check(remote.call(UI, "press", player.index, "atm-taken-next"), "next not found")
  local after = find(window(player), "atm-taken-camera").position
  log("camera", serpent.line(before), "->", serpent.line(after))
  check(before.x ~= after.x or before.y ~= after.y, "next did not move the camera")
  check(remote.call(UI, "press", player.index, "atm-taken-pick-2", true), "row 2 not found")
  return "ask_ticked"
end

STEPS.ask_ticked = function(player)
  check(find(window(player), "atm-taken-pick-2").state, "row 2 not ticked")
  shot(player, "3-ask-one-ticked")
  return "ask_show"
end

STEPS.ask_show = function(player)
  check(remote.call(UI, "press", player.index, "atm-taken-show-1"), "show not found")
  check(player.controller_type == defines.controllers.remote, "show should open remote view")
  player.set_controller { type = defines.controllers.character, character = player.character }
  check(remote.call(UI, "press", player.index, "atm-confirm"), "confirm not found")
  return "built"
end

-- One spot ticked out of several: Confirm plans again with only that spot
-- cleared and builds; exactly one pole is ordered for deconstruction.
STEPS.built = function(player)
  local s = player.surface
  local ghosts = s.count_entities_filtered { type = "entity-ghost" }
  if ghosts == 0 then return end
  local marked = s.count_entities_filtered { name = "small-electric-pole", to_be_deconstructed = true }
  log("ghosts", ghosts, "poles marked", marked)
  check(marked == 1, "expected exactly one pole marked for deconstruction, got " .. marked)
  shot(player, "4-built")
  return "done"
end

script.on_event(defines.events.on_tick, function(event)
  if state.step == "done" or event.tick < 30 then return end
  local player = game.get_player(1)
  if not player then return end
  local ok, res = pcall(STEPS[state.step], player)
  if not ok then
    state.step = "done"
    finish(false, res)
  elseif res then
    state.step = res
    if res == "done" then finish(true) end
  elseif event.tick > 3000 then
    state.step = "done"
    finish(false, "timed out in step " .. state.step)
  end
end)
