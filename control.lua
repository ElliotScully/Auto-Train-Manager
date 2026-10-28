require("scripts.remote")

local planner = require("scripts.planner")
local executor = require("scripts.executor")
local preview = require("scripts.preview")
local util = require("scripts.util")

local TOOL = "atm-signal-planner"

local function init_storage()
  storage.atm_previews = storage.atm_previews or {}
  storage.atm_renders = storage.atm_renders or {}
  storage.atm_instant = storage.atm_instant or {}
  -- Running plans, one per player: { job, execute = bool }. Each tick runs
  -- one slice of every job; the job is plain data, so it survives saves and
  -- is the same on every multiplayer client.
  storage.atm_plan_jobs = storage.atm_plan_jobs or {}
  executor.init()
end

script.on_init(init_storage)
script.on_configuration_changed(init_storage)

local function cancel_job(player_index)
  storage.atm_plan_jobs = storage.atm_plan_jobs or {}
  storage.atm_plan_jobs[player_index] = nil
  local player = game.get_player(player_index)
  if player then preview.clear_progress(player) end
end

-- Starts planning `area`. execute = true builds the plan as soon as it is
-- ready (a re-plan at confirm time) instead of showing the preview.
local function start_plan(player, surface, area, execute)
  cancel_job(player.index)
  preview.clear(player)
  storage.atm_previews[player.index] = nil
  storage.atm_plan_jobs[player.index] = { job = planner.start(surface, player.force, area), execute = execute }
  preview.show_progress(player, planner.progress(storage.atm_plan_jobs[player.index].job))
end

local function execute_plan(player, plan)
  local instant = player.admin and (storage.atm_instant or {})[player.index] or false
  executor.execute(player, plan, { instant = instant })
end

local function finish_job(player, entry)
  preview.clear_progress(player)
  local plan = planner.result(entry.job)
  if not plan then
    util.flying_text(player, { "atm.no-rails" })
    return
  end
  if entry.execute then
    execute_plan(player, plan)
  else
    storage.atm_previews[player.index] = { plan = plan, length_info = plan.length_info }
    preview.show(player, plan, plan.length_info)
  end
end

local function run_jobs()
  local jobs = storage.atm_plan_jobs
  if not jobs or next(jobs) == nil then return end
  local indexes = {}
  for index in pairs(jobs) do indexes[#indexes + 1] = index end
  table.sort(indexes)
  for _, index in ipairs(indexes) do
    local entry = jobs[index]
    local player = game.get_player(index)
    if not (player and player.valid) then
      jobs[index] = nil
    else
      -- Rails or signals removed while planning make a step fail: drop the
      -- job and ask for a new selection rather than stopping the game.
      local ok, done = pcall(planner.step, entry.job)
      if not ok then
        cancel_job(index)
        player.print({ "atm.plan-failed" })
      elseif done then
        jobs[index] = nil
        finish_job(player, entry)
      else
        preview.update_progress(player, planner.progress(entry.job))
      end
    end
  end
end

script.on_event(defines.events.on_player_selected_area, function(event)
  if event.item ~= TOOL then return end
  local player = game.get_player(event.player_index)
  if not player then return end
  start_plan(player, event.surface, event.area, false)
end)

script.on_event(defines.events.on_player_alt_selected_area, function(event)
  if event.item ~= TOOL then return end
  local player = game.get_player(event.player_index)
  if not player then return end
  cancel_job(player.index)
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
    if surface then start_plan(player, surface, plan.area, true) end
    return
  end
  execute_plan(player, plan)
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
  elseif element.name == "atm-cancel-plan" then
    cancel_job(player.index)
  elseif element.name == "atm-unpause" then
    executor.unpause_trains(player.index)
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
  if storage.atm_plan_jobs then storage.atm_plan_jobs[event.player_index] = nil end
  storage.atm_previews[event.player_index] = nil
end)

-- The same actions as the selection tool and the Confirm button, for
-- scripts (and in-game tests): events like these cannot be raised by script.
remote.add_interface("auto-train-manager-ui", {
  select_area = function(player_index, area)
    local player = game.get_player(player_index)
    if player then start_plan(player, player.surface, area, false) end
  end,
  confirm = function(player_index)
    local player = game.get_player(player_index)
    if player then confirm(player) end
  end,
})

script.on_event(defines.events.on_tick, function(event)
  run_jobs()
  executor.on_tick(event)
end)
