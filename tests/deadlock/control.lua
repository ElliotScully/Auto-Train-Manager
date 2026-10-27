-- Runs the trains of a loaded save and reports trains stuck at signals.
-- At the first tick every rail network is planned and built instantly
-- (unless the empty marker mod atm-deadlock-keep is enabled: then the save's
-- own signals stay, as a baseline), then every train is watched.
-- Output lines are prefixed "ATM-DL" for tests/deadlock.sh.
local planner = require("__auto-train-manager__.scripts.planner")
local executor = require("__auto-train-manager__.scripts.executor")
local rail_graph = require("__auto-train-manager__.scripts.rail_graph")

local CHECK = 300          -- ticks between checks
local STUCK = 3600         -- waiting at a signal this long counts as stuck
local SAMPLE = 60          -- ticks between wait samples
local REBUILD = script.active_mods["atm-deadlock-keep"] == nil
-- Planner knobs as JSON, from the startup setting of the atm-deadlock-opts
-- marker mod (tests/deadlock.sh <save> <ticks> '<json>').
local TUNING = settings.startup["atm-dl-tuning"] and helpers.json_to_table(settings.startup["atm-dl-tuning"].value) or nil

local function out(...)
  local parts = { ... }
  for i = 1, #parts do parts[i] = tostring(parts[i]) end
  print("ATM-DL " .. table.concat(parts, " "))
end

local function fmt(p) return string.format("(%.1f,%.1f)", p.x, p.y) end

-- States of a train that wants to move but cannot (names that exist in
-- this game version only).
local WAITING = {}
for _, name in ipairs({ "wait_signal", "destination_full", "no_path", "path_lost" }) do
  if defines.train_state[name] then WAITING[defines.train_state[name]] = name end
end

local function rebuild()
  local surface, force = game.surfaces.nauvis, game.forces.player
  local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
  for _, e in ipairs(surface.find_entities_filtered { type = rail_graph.RAIL_TYPES, force = force }) do
    x0, y0 = math.min(x0, e.position.x), math.min(y0, e.position.y)
    x1, y1 = math.max(x1, e.position.x), math.max(y1, e.position.y)
  end
  local plan = planner.plan(surface, force, { { x0 - 1, y0 - 1 }, { x1 + 1, y1 + 1 } }, { tuning = TUNING })
  executor.execute(nil, plan, { instant = true })
  out("rebuilt", #plan.placements, "placements", #plan.removals, "removals")
end

-- Comparison run: Rail Signal Planner (tests/deadlock.sh with RSP_MOD set
-- and tuning {"rsp":{"train_length":41,"distance":20}}) over the whole
-- network, its ghosts built and its removals and upgrades applied at once.
function rsp_rebuild(opts)
  local surface, force = game.surfaces.nauvis, game.forces.player
  local player = game.players[1]
  if player.surface ~= surface then player.teleport({ 0, 0 }, surface) end
  local rails = remote.call("rsp-test", "run", player.index, opts.train_length, opts.distance, opts.square)
  local removed, replaced, built = 0, 0, 0
  for _, e in ipairs(surface.find_entities_filtered { type = rail_graph.SIGNAL_TYPES, force = force, to_be_deconstructed = true }) do
    e.destroy(); removed = removed + 1
  end
  for _, e in ipairs(surface.find_entities_filtered { type = rail_graph.SIGNAL_TYPES, force = force, to_be_upgraded = true }) do
    local target = e.get_upgrade_target()
    local spec = { name = target.name, position = e.position, direction = e.direction, rail_layer = e.rail_layer, force = force }
    e.destroy()
    if surface.create_entity(spec) then replaced = replaced + 1 end
  end
  for _, g in ipairs(surface.find_entities_filtered { type = "entity-ghost", ghost_type = rail_graph.SIGNAL_TYPES, force = force }) do
    if g.revive() then built = built + 1 end
  end
  out("rsp rails", rails, "removed", removed, "upgraded", replaced, "built", built)
end

-- Throughput: trains arriving at a station.
script.on_event(defines.events.on_train_changed_state, function(event)
  if storage.started and event.train.state == defines.train_state.wait_station then
    storage.arrivals = (storage.arrivals or 0) + 1
  end
end)

script.on_event(defines.events.on_tick, function(event)
  if not storage.started then
    storage.started = true
    storage.waiting = {}
    storage.reported = {}
    -- Trains already waiting at a signal when the save was made may be in an
    -- old lockup that no signal change can undo: remove them, so both runs
    -- start clean.
    local removed = 0
    for _, train in ipairs(game.train_manager.get_trains { surface = game.surfaces.nauvis }) do
      if not train.manual_mode and WAITING[train.state] and train.speed == 0 then
        local front = train.front_stock or train.carriages[1]
        out("removed waiting train", train.id, WAITING[train.state], "front", fmt(front.position))
        for _, carriage in ipairs(train.carriages) do carriage.destroy() end
        removed = removed + 1
      end
    end
    if TUNING and TUNING.rsp then rsp_rebuild(TUNING.rsp) elseif REBUILD then rebuild() else out("kept original signals") end
    return
  end
  -- Stopped time: every SAMPLE ticks, each train waiting at a signal adds
  -- SAMPLE ticks, to the total and to that signal (trains stuck for good
  -- are counted apart, so one lockup does not swamp the measure).
  if event.tick % SAMPLE == 0 then
    storage.wait = storage.wait or { total = 0, chain = 0, rail = 0, by_signal = {} }
    local w = storage.wait
    for _, train in ipairs(game.train_manager.get_trains { surface = game.surfaces.nauvis }) do
      if not train.manual_mode and train.state == defines.train_state.wait_signal
          and not storage.reported[train.id] then
        w.total = w.total + SAMPLE
        local signal = train.signal
        if signal and signal.valid then
          local chain = signal.type == "rail-chain-signal"
          w[chain and "chain" or "rail"] = w[chain and "chain" or "rail"] + SAMPLE
          local key = (chain and "chain" or "rail") .. fmt(signal.position)
          w.by_signal[key] = (w.by_signal[key] or 0) + SAMPLE
        end
      end
    end
  end
  if event.tick % CHECK ~= 0 then return end
  local now = {}
  local waiting_count = 0
  for _, train in ipairs(game.train_manager.get_trains { surface = game.surfaces.nauvis }) do
    if not train.manual_mode and WAITING[train.state] then
      local since = storage.waiting[train.id] or event.tick
      now[train.id] = since
      waiting_count = waiting_count + 1
      if event.tick - since >= STUCK and not storage.reported[train.id] then
        storage.reported[train.id] = true
        local front = train.front_stock or train.carriages[1]
        local signal = train.signal
        out("stuck train", train.id, WAITING[train.state], "front", fmt(front.position),
          "length", #train.carriages, "since_tick", since, "signal",
          signal and (signal.name .. fmt(signal.position)) or "-")
        local schedule = train.get_schedule()
        local records = {}
        for k = 1, schedule.get_record_count() do
          local r = schedule.get_record({ schedule_index = k })
          records[#records + 1] = (k == schedule.current and "*" or "") .. tostring(r and r.station)
        end
        local locos = {}
        for _, l in ipairs(train.locomotives.front_movers) do locos[#locos + 1] = "F" .. fmt(l.position) .. "o" .. l.orientation end
        for _, l in ipairs(train.locomotives.back_movers) do locos[#locos + 1] = "B" .. fmt(l.position) .. "o" .. l.orientation end
        out("  schedule", table.concat(records, " | "), "locos", table.concat(locos, " "), "station", train.station and train.station.backer_name or "-")
      end
    end
  end
  storage.waiting = now
  if event.tick % 18000 == 0 then
    local stuck = 0
    for _, since in pairs(now) do if event.tick - since >= STUCK then stuck = stuck + 1 end end
    local w = storage.wait
    out("tick", event.tick, "waiting", waiting_count, "stuck", stuck, "station_arrivals", storage.arrivals or 0,
      "signal_wait_s", math.floor(w.total / 60), "chain_s", math.floor(w.chain / 60), "rail_s", math.floor(w.rail / 60))
    local keys = {}
    for key in pairs(w.by_signal) do keys[#keys + 1] = key end
    table.sort(keys, function(a, b) return w.by_signal[a] > w.by_signal[b] end)
    local top = {}
    for k = 1, math.min(12, #keys) do top[#top + 1] = keys[k] .. "=" .. math.floor(w.by_signal[keys[k]] / 60) end
    out("top_waits", table.concat(top, " "))
  end
end)
