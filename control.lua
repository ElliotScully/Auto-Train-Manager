require("scripts.remote")

local planner = require("scripts.planner")
local executor = require("scripts.executor")
local preview = require("scripts.preview")
local train_length = require("scripts.train_length")
local util = require("scripts.util")

local TOOL = "atm-signal-planner"

local function init_storage()
  storage.atm_previews = storage.atm_previews or {}
  storage.atm_renders = storage.atm_renders or {}
  storage.atm_instant = storage.atm_instant or {}
  executor.init()
end

script.on_init(init_storage)
script.on_configuration_changed(init_storage)

-- Collects rails, measures train length and plans. Returns plan, length_info or nil when no rails.
local function make_plan(surface, force, area)
  local rails, stops = planner.collect(surface, force, area)
  if #rails == 0 then return nil end
  local length, info = train_length.detect(surface, force, rails, stops)
  local plan = planner.plan(surface, force, area, { train_length = length })
  return plan, info
end

local function plan_for_player(player, surface, area)
  local plan, info = make_plan(surface, player.force, area)
  if not plan then
    util.flying_text(player, { "atm.no-rails" })
    preview.clear(player)
    storage.atm_previews[player.index] = nil
    return
  end
  storage.atm_previews[player.index] = { plan = plan, length_info = info }
  preview.show(player, plan, info)
end

script.on_event(defines.events.on_player_selected_area, function(event)
  if event.item ~= TOOL then return end
  local player = game.get_player(event.player_index)
  if not player then return end
  plan_for_player(player, event.surface, event.area)
end)

script.on_event(defines.events.on_player_alt_selected_area, function(event)
  if event.item ~= TOOL then return end
  local player = game.get_player(event.player_index)
  if not player then return end
  preview.clear(player)
  storage.atm_previews[player.index] = nil
end)

local function plan_is_stale(plan)
  for _, rail in ipairs(plan.rails) do
    if not rail.valid then return true end
  end
  for _, entity in ipairs(plan.removals) do
    if not entity.valid then return true end
  end
  return false
end

local function confirm(player)
  local entry = storage.atm_previews[player.index]
  preview.clear(player)
  storage.atm_previews[player.index] = nil
  if not entry then return end

  local plan = entry.plan
  if plan_is_stale(plan) then
    local surface = game.get_surface(plan.surface_index)
    if not surface then return end
    plan = make_plan(surface, player.force, plan.area)
    if not plan then
      util.flying_text(player, { "atm.no-rails" })
      return
    end
  end
  local instant = player.admin and (storage.atm_instant or {})[player.index] or false
  executor.execute(player, plan, { instant = instant })
end

script.on_event(defines.events.on_gui_click, function(event)
  local element = event.element
  if not (element and element.valid) then return end
  local player = game.get_player(event.player_index)
  if not player then return end
  if element.name == "atm-confirm" then
    confirm(player)
  elseif element.name == "atm-cancel" then
    preview.clear(player)
    storage.atm_previews[player.index] = nil
  end
end)

local function give_planner(player)
  if not player.clear_cursor() or not player.cursor_stack then return end
  player.cursor_stack.set_stack({ name = TOOL, count = 1 })
end

-- The shortcut uses action "spawn-item", so the engine handles it; the key binding is ours.
script.on_event("atm-give-planner", function(event)
  local player = game.get_player(event.player_index)
  if player then give_planner(player) end
end)

script.on_event(defines.events.on_gui_checked_state_changed, function(event)
  local element = event.element
  if not (element and element.valid and element.name == "atm-instant") then return end
  local player = game.get_player(event.player_index)
  if not player then return end
  storage.atm_instant = storage.atm_instant or {}
  storage.atm_instant[player.index] = player.admin and element.state or nil
end)

script.on_event(defines.events.on_player_removed, function(event)
  if storage.atm_instant then storage.atm_instant[event.player_index] = nil end
  storage.atm_previews[event.player_index] = nil
end)

script.on_event(defines.events.on_tick, function(event)
  executor.on_tick(event)
end)
