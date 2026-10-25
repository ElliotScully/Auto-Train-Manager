-- Applies a plan from scripts/planner.lua, either through construction bots
-- (ghosts + deconstruction orders, one undo item) or instantly (editor/cheat mode).
-- Bot jobs are tracked in storage.atm_jobs and polled every 60 ticks.

local M = {}

local CHECK_INTERVAL = 60
local TIMEOUT_TICKS = 36000

local SIGNAL_NAMES = { rail = "rail-signal", chain = "rail-chain-signal" }

function M.init()
  storage.atm_jobs = storage.atm_jobs or {}
  storage.atm_next_job_id = storage.atm_next_job_id or 1
end

local function is_instant(player)
  return player.controller_type == defines.controllers.editor or player.cheat_mode
end

local function format_position(pos)
  return string.format("[gps=%d,%d]", math.floor(pos.x), math.floor(pos.y))
end

-- Trains with any carriage on a plan rail. Uses LuaTrain.get_rails() on the
-- force's trains on this surface: one engine call per train, no area scans,
-- and it catches carriages straddling a rail joint. Returns sorted train ids.
local function find_trains_on_rails(surface, force, rails)
  local rail_set = {}
  for _, rail in ipairs(rails) do
    if rail.valid then rail_set[rail.unit_number] = true end
  end
  local ids = {}
  for _, train in ipairs(game.train_manager.get_trains { surface = surface, force = force }) do
    for _, rail in ipairs(train.get_rails()) do
      if rail_set[rail.unit_number] then
        ids[#ids + 1] = train.id
        break
      end
    end
  end
  table.sort(ids)
  return ids
end

local function pause_trains(train_ids)
  local paused = {}
  for _, id in ipairs(train_ids) do
    local train = game.train_manager.get_train_by_id(id)
    if train and train.valid and not train.manual_mode then
      train.manual_mode = true
      train.speed = 0
      paused[#paused + 1] = id
    end
  end
  return paused
end

local function resume_trains(paused)
  for _, id in ipairs(paused) do
    local train = game.train_manager.get_train_by_id(id)
    if train and train.valid then train.manual_mode = false end
  end
end

local function warn_place_failed(player, plan, position)
  plan.warnings[#plan.warnings + 1] = { kind = "place_failed", position = position }
  player.print("Auto Train Manager: could not place signal at " .. format_position(position))
end

local function execute_instant(player, plan, surface, force)
  local removed, placed = 0, 0
  for _, entity in ipairs(plan.removals) do
    if entity.valid then
      entity.destroy()
      removed = removed + 1
    end
  end
  for _, p in ipairs(plan.placements) do
    local entity = surface.create_entity {
      name = SIGNAL_NAMES[p.kind], position = p.position, direction = p.direction,
      rail_layer = p.rail_layer, force = force,
    }
    if entity then
      placed = placed + 1
    else
      warn_place_failed(player, plan, p.position)
    end
  end
  player.print(string.format("Auto Train Manager: signals replaced instantly (%d removed, %d placed).",
    removed, placed))
end

local function execute_bots(player, plan, surface, force)
  local paused = pause_trains(find_trains_on_rails(surface, force, plan.rails))

  -- All orders in one tick: the first opens a new undo item, the rest join it.
  local undo_index = 0
  local function next_undo_index()
    local i = undo_index
    undo_index = 1
    return i
  end

  local removals = {}
  for _, entity in ipairs(plan.removals) do
    if entity.valid then
      if entity.type == "entity-ghost" then
        entity.destroy()
      elseif entity.order_deconstruction(force, player, next_undo_index()) then
        removals[#removals + 1] = entity
      end
    end
  end

  local ghosts = {}
  for _, p in ipairs(plan.placements) do
    local ghost = surface.create_entity {
      name = "entity-ghost", inner_name = SIGNAL_NAMES[p.kind], position = p.position,
      direction = p.direction, rail_layer = p.rail_layer, force = force,
      player = player, undo_index = next_undo_index(),
    }
    if ghost then
      ghosts[#ghosts + 1] = ghost
    else
      warn_place_failed(player, plan, p.position)
    end
  end

  local job_id = storage.atm_next_job_id
  storage.atm_next_job_id = job_id + 1
  storage.atm_jobs[job_id] = {
    id = job_id,
    player_index = player.index,
    started_tick = game.tick,
    paused_trains = paused,
    ghosts = ghosts,
    removals = removals,
  }
  player.print(string.format(
    "Auto Train Manager: job %d started (%d removals, %d ghosts, %d trains paused).",
    job_id, #removals, #ghosts, #paused))
  return job_id
end

function M.execute(player, plan)
  M.init()
  local surface = game.get_surface(plan.surface_index)
  local force = game.forces[plan.force_name]
  if not (surface and force) then
    player.print("Auto Train Manager: plan surface or force no longer exists.")
    return nil
  end
  plan.warnings = plan.warnings or {}
  if is_instant(player) then
    execute_instant(player, plan, surface, force)
    return nil
  end
  return execute_bots(player, plan, surface, force)
end

local function job_done(job)
  for _, ghost in ipairs(job.ghosts) do
    if ghost.valid then return false end
  end
  for _, entity in ipairs(job.removals) do
    if entity.valid and entity.to_be_deconstructed() then return false end
  end
  return true
end

local function finish(job_id, job, message)
  resume_trains(job.paused_trains)
  storage.atm_jobs[job_id] = nil
  local player = game.get_player(job.player_index)
  if player and player.valid then player.print(message) end
end

function M.on_tick(event)
  if event.tick % CHECK_INTERVAL ~= 0 then return end
  local jobs = storage.atm_jobs
  if not jobs or next(jobs) == nil then return end
  -- Integer keys, sorted: deterministic finish order.
  local ids = {}
  for id in pairs(jobs) do ids[#ids + 1] = id end
  table.sort(ids)
  for _, id in ipairs(ids) do
    local job = jobs[id]
    if job_done(job) then
      finish(id, job, string.format("Auto Train Manager: job %d complete, trains resumed.", id))
    elseif event.tick - job.started_tick >= TIMEOUT_TICKS then
      finish(id, job, string.format(
        "Auto Train Manager: job %d timed out after 10 minutes, trains resumed. Unbuilt ghosts remain.", id))
    end
  end
end

return M
