-- Remote interface used by the test harness.
local planner = require("scripts.planner")
local executor = require("scripts.executor")

remote.add_interface("auto-train-manager", {
  collect = function(surface_index, force_name, area)
    return planner.collect(game.get_surface(surface_index), game.forces[force_name], area)
  end,
  plan = function(surface_index, force_name, area, train_length)
    return planner.plan(game.get_surface(surface_index), game.forces[force_name], area,
      { train_length = train_length })
  end,
  -- player_index may be nil for scripted runs (no undo, messages to everyone).
  execute = function(player_index, plan, opts)
    return executor.execute(player_index and game.get_player(player_index), plan, opts)
  end,
})
