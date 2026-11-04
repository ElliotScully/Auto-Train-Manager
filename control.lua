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
  -- Per player: what to do where every signal spot of a joint is taken
  -- ("move" | "ask" | "demolish", see preview.TAKEN_POLICIES).
  storage.atm_taken_policy = storage.atm_taken_policy or {}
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

local function taken_policy(player)
  return (storage.atm_taken_policy or {})[player.index] or "move"
end

-- Starts planning `area`. execute = true builds the plan as soon as it is
-- ready (a re-plan at confirm time) instead of showing the preview.
-- demolish: see planner.start; by default from the player's taken-spot policy.
local function start_plan(player, surface, area, execute, demolish)
  cancel_job(player.index)
  preview.clear(player)
  storage.atm_previews[player.index] = nil
  if demolish == nil and taken_policy(player) ~= "move" then demolish = true end
  storage.atm_plan_jobs[player.index] = {
    job = planner.start(surface, player.force, area, { demolish = demolish }), execute = execute,
  }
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
    local taken = { policy = taken_policy(player), demolish = {}, current = 1 }
    storage.atm_previews[player.index] = { plan = plan, length_info = plan.length_info, taken = taken }
    preview.show(player, plan, plan.length_info, taken)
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

-- Rails or old signals gone, or something built on a planned spot since
-- planning (a spot whose entities are to be demolished does not count).
local function plan_is_stale(plan)
  for _, rail in ipairs(plan.rails) do
    if not rail.valid then return true end
  end
  for _, entity in ipairs(plan.removals) do
    if not entity.valid then return true end
  end
  local surface = game.get_surface(plan.surface_index)
  local clearing = {}
  for _, c in ipairs(plan.conflicts or {}) do clearing[string.format("%g,%g", c.position.x, c.position.y)] = true end
  for _, p in ipairs(plan.placements) do
    if p.rail_layer == defines.rail_layer.ground and not clearing[string.format("%g,%g", p.position.x, p.position.y)]
      and planner.spot_taken(surface, p.position) then
      return true
    end
  end
  return false
end

-- Location keys of the taken spots the player ticked in "ask" mode, and
-- whether that is all of them.
local function chosen_demolitions(entry)
  local keys, all = {}, true
  for k, conflict in ipairs(entry.plan.conflicts or {}) do
    if entry.taken.demolish[k] then keys[conflict.key] = true else all = false end
  end
  return keys, all
end

local function confirm(player)
  local entry = storage.atm_previews[player.index]
  preview.clear(player)
  storage.atm_previews[player.index] = nil
  if not entry then return end

  local plan = entry.plan
  local surface = game.get_surface(plan.surface_index)
  -- "Ask" with some spots left alone: plan again with only the ticked spots
  -- cleared, so the signals of the others move as in "move" mode.
  local demolish, all = nil, true
  if entry.taken and entry.taken.policy == "ask" then demolish, all = chosen_demolitions(entry) end
  if not all or plan_is_stale(plan) then
    if surface then start_plan(player, surface, plan.area, true, demolish) end
    return
  end
  execute_plan(player, plan)
end

-- Plan window controls for taken spots.
local function on_taken_click(player, element)
  local entry = storage.atm_previews[player.index]
  if not (entry and entry.taken) then return end
  local taken, conflicts = entry.taken, entry.plan.conflicts or {}
  local name = element.name
  if name == "atm-taken-all" or name == "atm-taken-none" then
    for k = 1, #conflicts do taken.demolish[k] = name == "atm-taken-all" end
  elseif name == "atm-taken-next" then
    taken.current = taken.current % #conflicts + 1
  elseif name == "atm-taken-prev" then
    taken.current = (taken.current - 2) % #conflicts + 1
  elseif name:find("^atm%-taken%-show%-") then
    taken.current = element.tags.conflict
    player.set_controller({ type = defines.controllers.remote, position = conflicts[taken.current].position,
      surface = entry.plan.surface_index })
  else
    return
  end
  preview.refresh_gui(player, entry.plan, entry.length_info, taken)
end

local function on_click(player, element)
  if element.name == "atm-confirm" then
    confirm(player)
  elseif element.name == "atm-cancel" then
    preview.clear(player)
    storage.atm_previews[player.index] = nil
  elseif element.name == "atm-cancel-plan" then
    cancel_job(player.index)
  elseif element.name == "atm-unpause" then
    executor.unpause_trains(player.index)
  elseif element.name:find("^atm%-taken%-") then
    on_taken_click(player, element)
  end
end

-- Changing the taken-spot policy plans the selection again, so the preview
-- always shows what Confirm builds.
local function on_selection(player, element)
  if element.name ~= "atm-taken-policy" then return end
  storage.atm_taken_policy = storage.atm_taken_policy or {}
  storage.atm_taken_policy[player.index] = preview.TAKEN_POLICIES[element.selected_index]
  local entry = storage.atm_previews[player.index]
  local surface = entry and game.get_surface(entry.plan.surface_index)
  if surface then start_plan(player, surface, entry.plan.area, false) end
end

local function on_checked(player, element)
  if element.name == "atm-instant" then
    storage.atm_instant = storage.atm_instant or {}
    storage.atm_instant[player.index] = player.admin and element.state or nil
  elseif element.name:find("^atm%-taken%-pick%-") then
    local entry = storage.atm_previews[player.index]
    if entry and entry.taken then entry.taken.demolish[element.tags.conflict] = element.state end
  end
end

local function gui_handler(handler)
  return function(event)
    local element = event.element
    if not (element and element.valid) then return end
    local player = game.get_player(event.player_index)
    if player then handler(player, element) end
  end
end
script.on_event(defines.events.on_gui_click, gui_handler(on_click))
script.on_event(defines.events.on_gui_selection_state_changed, gui_handler(on_selection))
script.on_event(defines.events.on_gui_checked_state_changed, gui_handler(on_checked))

local function give_planner(player)
  if not player.clear_cursor() or not player.cursor_stack then return end
  player.cursor_stack.set_stack({ name = TOOL, count = 1 })
end

-- The shortcut uses action "spawn-item", so the engine handles it; the key binding is ours.
script.on_event("atm-give-planner", function(event)
  local player = game.get_player(event.player_index)
  if player then give_planner(player) end
end)

script.on_event(defines.events.on_player_removed, function(event)
  if storage.atm_instant then storage.atm_instant[event.player_index] = nil end
  if storage.atm_taken_policy then storage.atm_taken_policy[event.player_index] = nil end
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
  -- Uses the named element of the player's screen GUI as the player would:
  -- a click, or for a checkbox / drop-down setting `value` (state / index).
  -- Returns false when there is no such element.
  press = function(player_index, name, value)
    local player = game.get_player(player_index)
    local function find(element)
      if element.name == name then return element end
      for _, child in ipairs(element.children) do
        local found = find(child)
        if found then return found end
      end
    end
    local element = player and find(player.gui.screen)
    if not element then return false end
    if element.type == "checkbox" then
      element.state = value
      on_checked(player, element)
    elseif element.type == "drop-down" then
      element.selected_index = value
      on_selection(player, element)
    else
      on_click(player, element)
    end
    return true
  end,
})

script.on_event(defines.events.on_tick, function(event)
  run_jobs()
  executor.on_tick(event)
end)
