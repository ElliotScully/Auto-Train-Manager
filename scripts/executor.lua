-- Applies a plan from scripts/planner.lua, either through construction bots
-- (ghosts + deconstruction/upgrade orders, one undo item) or instantly
-- (the plan window's instant-build checkbox, editor or cheat mode, or
-- opts.instant for scripted use without a player). Entities on signal spots
-- the player chose to clear (plan.demolitions) are removed with the old
-- signals.
-- Bot jobs are tracked in storage.atm_jobs and polled every 60 ticks.

local build_progress = require("scripts.build_progress")
local waterways = require("scripts.waterways")

local M = {}

local CHECK_INTERVAL = 60
local TIMEOUT_TICKS = 36000
-- No step done for this long: release the trains and point at what is left.
local STALL_TICKS = 7200
local STALL_SHOWN = 3

-- Rail signal or buoy, for a placement.
local function signal_name(p)
  return waterways.signal_name(p.kind, p.waterway)
end

function M.init()
  storage.atm_jobs = storage.atm_jobs or {}
  storage.atm_next_job_id = storage.atm_next_job_id or 1
end

local function is_instant(player, opts)
  if opts.instant then return true end
  return player ~= nil and (player.controller_type == defines.controllers.editor or player.cheat_mode)
end

-- Messages go to the player, or to everyone for scripted runs without one.
local function notify(player, message)
  if player and player.valid then player.print(message) else game.print(message) end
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
  notify(player, "Auto Train Manager: could not place signal at " .. format_position(position))
end

-- Ground signals occupy one tile, which may be water beside a rail causeway.
-- Use the surface's cover tile so water variants and force overrides work too.
-- Buoys need the water, and water on or beside a waterway is never covered
-- (waterways.keep_water; the planner does not plan rail signals there).
local function landfill_tiles(plan, surface, force)
  local tiles, seen = {}, {}
  for _, p in ipairs(plan.placements) do
    if p.rail_layer == defines.rail_layer.ground and not p.waterway then
      local tile = surface.get_tile(p.position)
      if tile.collides_with("water_tile") and not waterways.keep_water(surface, p.position) then
        local cover = surface.get_default_cover_tile(force, tile.name) or tile.prototype.default_cover_tile
        local key = tile.position.x .. "," .. tile.position.y
        if cover and not seen[key] then
          seen[key] = true
          tiles[#tiles + 1] = { name = cover.name, position = tile.position }
        end
      end
    end
  end
  return tiles
end

-- Instant mode mines what stands on a signal spot (items spill on the
-- ground), so nothing is lost silently.
local function demolish_instant(entity)
  if entity.type == "entity-ghost" then
    entity.destroy()
  elseif not entity.mine { force = true, raise_destroyed = true } then
    entity.destroy { raise_destroy = true }
  end
end

local function execute_instant(player, plan, surface, force, tiles)
  if #tiles > 0 then surface.set_tiles(tiles, true, false) end
  local removed, placed = 0, 0
  for _, entity in ipairs(plan.demolitions or {}) do
    if entity.valid then
      demolish_instant(entity)
      removed = removed + 1
    end
  end
  for _, entity in ipairs(plan.removals) do
    if entity.valid then
      entity.destroy()
      removed = removed + 1
    end
  end
  for _, p in ipairs(plan.placements) do
    local entity = surface.create_entity {
      name = signal_name(p), position = p.position, direction = p.direction,
      rail_layer = p.rail_layer, force = force,
    }
    if entity then
      placed = placed + 1
    else
      warn_place_failed(player, plan, p.position)
    end
  end
  notify(player, string.format("Auto Train Manager: signals replaced instantly (%d removed, %d placed).",
    removed, placed))
end

local function location_key(position, direction, rail_layer)
  return string.format("%g,%g,%d,%d", position.x, position.y, direction, rail_layer)
end

-- Removals (real signals only) that sit exactly where a placement of the other
-- kind goes. Those are upgraded in place: a ghost on top of a signal cannot be
-- built until the old one is gone, and an upgrade is one bot trip. Only within
-- a fast-replace group (rail signals, or buoys): a rail signal on a waterway
-- cannot be upgraded to a buoy, so it is removed and the buoy built after.
-- Returns placement index -> removal entity, and the set of upgraded removals.
local function find_swaps(plan)
  local by_location = {}
  for _, entity in ipairs(plan.removals) do
    if entity.valid and entity.type ~= "entity-ghost" then
      by_location[location_key(entity.position, entity.direction, entity.rail_layer)] = entity
    end
  end
  local swaps, swapped = {}, {}
  for i, p in ipairs(plan.placements) do
    local entity = by_location[location_key(p.position, p.direction, p.rail_layer)]
    local target = signal_name(p)
    if entity and entity.name ~= target and not swapped[entity.unit_number]
        and entity.prototype.fast_replaceable_group == prototypes.entity[target].fast_replaceable_group then
      swaps[i] = entity
      swapped[entity.unit_number] = true
    end
  end
  return swaps, swapped
end

local function execute_bots(player, plan, surface, force, tiles)
  local paused = pause_trains(find_trains_on_rails(surface, force, plan.rails))
  local swaps, swapped = find_swaps(plan)

  -- All orders in one tick: the first opens a new undo item, the rest join it.
  local undo_index = 0
  local function next_undo_index()
    local i = undo_index
    undo_index = 1
    return i
  end

  local removals = {}
  local to_remove = {}
  for _, entity in ipairs(plan.demolitions or {}) do to_remove[#to_remove + 1] = entity end
  for _, entity in ipairs(plan.removals) do to_remove[#to_remove + 1] = entity end
  for _, entity in ipairs(to_remove) do
    if entity.valid and not swapped[entity.unit_number] then
      if entity.type == "entity-ghost" then
        entity.destroy()
      elseif entity.order_deconstruction(force, player, next_undo_index()) then
        removals[#removals + 1] = entity
      end
    end
  end

  local ghosts, upgrades = {}, {}
  for _, tile in ipairs(tiles) do
    local ghost = surface.get_tile(tile.position).get_tile_ghosts(force)[1]
    if not ghost then
      ghost = surface.create_entity {
        name = "tile-ghost", inner_name = tile.name, position = tile.position,
        force = force, player = player, undo_index = next_undo_index(),
      }
    end
    if ghost then ghosts[#ghosts + 1] = ghost end
  end
  for i, p in ipairs(plan.placements) do
    local old = swaps[i]
    if old then
      if old.order_upgrade { target = signal_name(p), force = force, player = player,
            undo_index = next_undo_index() } then
        upgrades[#upgrades + 1] = old
      else
        warn_place_failed(player, plan, p.position)
      end
    else
      local ghost = surface.create_entity {
        name = "entity-ghost", inner_name = signal_name(p), position = p.position,
        direction = p.direction, rail_layer = p.rail_layer, force = force,
        player = player, undo_index = next_undo_index(),
      }
      if ghost then
        ghosts[#ghosts + 1] = ghost
      else
        warn_place_failed(player, plan, p.position)
      end
    end
  end

  local job_id = storage.atm_next_job_id
  storage.atm_next_job_id = job_id + 1
  storage.atm_jobs[job_id] = {
    id = job_id,
    player_index = player and player.index,
    started_tick = game.tick,
    paused_trains = paused,
    ghosts = ghosts,
    removals = removals,
    upgrades = upgrades,
    total = #ghosts + #removals + #upgrades,
  }
  M.refresh_progress(player and player.index)
  notify(player, string.format(
    "Auto Train Manager: job %d started (%d removals, %d ghosts, %d upgrades, %d trains paused).",
    job_id, #removals, #ghosts, #upgrades, #paused))
  return job_id
end

-- player may be nil for scripted use: no undo item, messages via game.print.
-- opts.instant forces instant mode.
function M.execute(player, plan, opts)
  opts = opts or {}
  M.init()
  local surface = game.get_surface(plan.surface_index)
  local force = game.forces[plan.force_name]
  if not (surface and force) then
    notify(player, "Auto Train Manager: plan surface or force no longer exists.")
    return nil
  end
  plan.warnings = plan.warnings or {}
  local tiles = landfill_tiles(plan, surface, force)
  if is_instant(player, opts) then
    execute_instant(player, plan, surface, force, tiles)
    return nil
  end
  return execute_bots(player, plan, surface, force, tiles)
end

-- Steps (ghosts to build, signals to remove or upgrade) the bots have not finished.
local function pending_steps(job)
  local pending = 0
  for _, ghost in ipairs(job.ghosts) do
    if ghost.valid then pending = pending + 1 end
  end
  for _, entity in ipairs(job.removals) do
    if entity.valid and entity.to_be_deconstructed() then pending = pending + 1 end
  end
  for _, entity in ipairs(job.upgrades or {}) do
    if entity.valid and entity.to_be_upgraded() then pending = pending + 1 end
  end
  return pending
end

local function job_done(job)
  return pending_steps(job) == 0
end

-- Shows (or hides, when the player has no job left) the player's build window.
function M.refresh_progress(player_index)
  local player = player_index and game.get_player(player_index)
  if not player then return end
  local status = { total = 0, pending = 0, paused = 0 }
  local has_job = false
  for _, job in pairs(storage.atm_jobs) do
    if job.player_index == player_index then
      has_job = true
      local pending = pending_steps(job)
      status.total = status.total + math.max(job.total or 0, pending)
      status.pending = status.pending + pending
      status.paused = status.paused + #job.paused_trains
    end
  end
  if has_job then build_progress.update(player, status) else build_progress.clear(player) end
end

-- Lets the player's paused trains go before the bots are done. A train the
-- job no longer tracks is not touched again when the job finishes.
function M.unpause_trains(player_index)
  for _, job in pairs(storage.atm_jobs) do
    if job.player_index == player_index then
      resume_trains(job.paused_trains)
      job.paused_trains = {}
    end
  end
  M.refresh_progress(player_index)
end

local function finish(job_id, job, message)
  resume_trains(job.paused_trains)
  storage.atm_jobs[job_id] = nil
  notify(job.player_index and game.get_player(job.player_index), message)
end

-- Gps tags of the first few steps still waiting.
local function waiting_spots(job)
  local tags = {}
  local function add(entity)
    if #tags < STALL_SHOWN then tags[#tags + 1] = format_position(entity.position) end
  end
  for _, ghost in ipairs(job.ghosts) do if ghost.valid then add(ghost) end end
  for _, entity in ipairs(job.removals) do
    if entity.valid and entity.to_be_deconstructed() then add(entity) end
  end
  return table.concat(tags, " ")
end

-- Robots that cannot reach or build a step (no items, out of range, a spot
-- they refuse) would keep the trains paused until the timeout.
local function check_stall(job, tick)
  local pending = pending_steps(job)
  if pending ~= job.last_pending then
    job.last_pending, job.last_change_tick = pending, tick
    return
  end
  if tick - (job.last_change_tick or job.started_tick) < STALL_TICKS or #job.paused_trains == 0 then return end
  resume_trains(job.paused_trains)
  job.paused_trains = {}
  notify(job.player_index and game.get_player(job.player_index), string.format(
    "Auto Train Manager: job %d made no progress for 2 minutes, trains resumed. %d steps still waiting, e.g. %s",
    job.id, pending, waiting_spots(job)))
end

function M.on_tick(event)
  if event.tick % CHECK_INTERVAL ~= 0 then return end
  local jobs = storage.atm_jobs
  if not jobs or next(jobs) == nil then return end
  -- Integer keys, sorted: deterministic finish order.
  local ids = {}
  for id in pairs(jobs) do ids[#ids + 1] = id end
  table.sort(ids)
  local owners, seen = {}, {}
  for _, id in ipairs(ids) do
    local owner = jobs[id].player_index
    if owner and not seen[owner] then
      seen[owner] = true
      owners[#owners + 1] = owner
    end
  end
  for _, id in ipairs(ids) do
    local job = jobs[id]
    check_stall(job, event.tick)
    if job_done(job) then
      finish(id, job, string.format("Auto Train Manager: job %d complete, trains resumed.", id))
    elseif event.tick - job.started_tick >= TIMEOUT_TICKS then
      finish(id, job, string.format(
        "Auto Train Manager: job %d timed out after 10 minutes, trains resumed. Unbuilt ghosts remain.", id))
    end
  end
  for _, owner in ipairs(owners) do M.refresh_progress(owner) end
end

return M
