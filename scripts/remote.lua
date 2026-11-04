-- Remote interface used by the test harness.
local planner = require("scripts.planner")
local executor = require("scripts.executor")

remote.add_interface("auto-train-manager", {
  collect = function(surface_index, force_name, area)
    return planner.collect(game.get_surface(surface_index), game.forces[force_name], area)
  end,
  -- tuning: planner knobs (see planner.start), e.g. { zone_gap = 30 }.
  -- demolish: see planner.start.
  plan = function(surface_index, force_name, area, train_length, tuning, demolish)
    return planner.plan(game.get_surface(surface_index), game.forces[force_name], area,
      { train_length = train_length, tuning = tuning, demolish = demolish })
  end,
  -- player_index may be nil for scripted runs (no undo, messages to everyone).
  execute = function(player_index, plan, opts)
    return executor.execute(player_index and game.get_player(player_index), plan, opts)
  end,
  -- The build window's "Un-pause all trains" button; nil is the scripted jobs.
  unpause_trains = function(player_index)
    executor.unpause_trains(player_index)
  end,
})
