-- Headless Cargo Ships cases (tests/cargo-ships.sh): a waterway loop with a
-- junction, a port and a Cargo Ships bridge carrying a rail line across it.
-- Planned and built by real construction robots (bot mode) and instantly.
local FRONT = defines.rail_direction.front
local BACK = defines.rail_direction.back
local NORTH = defines.direction.north
local EAST = defines.direction.east

local force

local function check(cond, msg)
  if not cond then error(msg, 2) end
end

local function count(list, pred)
  local n = 0
  for _, v in ipairs(list) do if pred(v) then n = n + 1 end end
  return n
end

local function create(surface, spec)
  spec.force = spec.force or force
  local entity = surface.create_entity(spec)
  assert(entity, "failed to create " .. spec.name .. " at " .. serpent.line(spec.position))
  return entity
end

local WATERWAYS = {
  ["straight-waterway"] = true, ["half-diagonal-waterway"] = true,
  ["curved-waterway-a"] = true, ["curved-waterway-b"] = true,
}
local function on_waterway(signal)
  local rails = signal.get_connected_rails()
  return rails[1] and WATERWAYS[rails[1].name] or false
end

-- Bridge at (BX, BY) facing north: Cargo Ships builds it over the three
-- waterway pieces of line A around BY, with invisible rails from x = BX - 5
-- to BX + 7 on y = BY. The rail line runs west from it, on land.
local BX, BY = 3, -101

-- Deep water everywhere, land west of x = -3 for the rails and the roboport.
local function new_surface(name)
  local surface = game.create_surface("cs-" .. name, { width = 512, height = 512 })
  surface.request_to_generate_chunks({ 0, -100 }, 6)
  surface.force_generate_chunk_requests()
  local tiles = {}
  for x = -100, 99 do
    for y = -250, 49 do tiles[#tiles + 1] = { name = x < -2 and "lab-dark-1" or "deepwater", position = { x, y } } end
  end
  surface.set_tiles(tiles)
  for _, e in ipairs(surface.find_entities({ { -100, -250 }, { 100, 50 } })) do e.destroy() end
  return surface
end

local function end_toward(rail, dx, dy)
  local f, b = rail.get_rail_end(FRONT), rail.get_rail_end(BACK)
  local function score(e) return e.location.position.x * dx + e.location.position.y * dy end
  if score(f) >= score(b) then return f end
  return b
end

-- One piece on from a rail end: turn = 0 straight, -1 left, +1 right.
local function extend(surface, rail_end, turn, planner)
  local want = (rail_end.location.direction + turn) % 16
  for _, ext in ipairs(rail_end.get_rail_extensions(planner)) do
    if ext.goal.direction == want and ext.name ~= "rail-ramp" then
      local rail = create(surface, { name = ext.name, position = ext.position, direction = ext.direction, raise_built = true })
      for _, e in ipairs({ FRONT, BACK }) do
        local re = rail.get_rail_end(e)
        local p = re.location.position
        if p.x == ext.goal.position.x and p.y == ext.goal.position.y then return re, rail end
      end
    end
  end
  error("no extension for turn " .. turn)
end

local function extend_all(surface, rail_end, turns, planner)
  local rails = {}
  for _, t in ipairs(turns) do
    local rail
    rail_end, rail = extend(surface, rail_end, t, planner)
    rails[#rails + 1] = rail
  end
  return rail_end, rails
end

local function repeat_turn(turn, n)
  local turns = {}
  for k = 1, n do turns[k] = turn end
  return turns
end

-- Clockwise waterway loop: line A north along x = 1 from y = 0, a U-turn
-- east, line B south, a U-turn back into A. A bypass with a port forks off
-- A to the east (a junction and a station). Returns the pieces of A and B,
-- the port and the bypass rails.
local A_PIECES = 110
local function waterway_loop(surface)
  local a = {}
  for k = 1, A_PIECES do
    a[k] = create(surface, { name = "straight-waterway", position = { 1, -2 * k + 1 }, direction = NORTH, raise_built = true })
  end
  local e = extend_all(surface, end_toward(a[A_PIECES], 0, -1), repeat_turn(1, 8), "waterway")
  local b = {}
  for k = 1, A_PIECES do e, b[k] = extend(surface, e, 0, "waterway") end
  e = extend_all(surface, e, repeat_turn(1, 8), "waterway")
  check(e.location.position.x == 1 and e.location.position.y == 0, "loop does not close: " .. serpent.line(e.location))
  -- Bypass east of A between pieces 10 and ~40, with a port on it.
  local fork = end_toward(a[10], 0, -1)
  local le, lane = extend_all(surface, fork, { 1, 1, -1, -1 }, "waterway")
  local straight = {}
  for k = 1, 16 do le, straight[k] = extend(surface, le, 0, "waterway") end
  extend_all(surface, le, { -1, -1, 1, 1 }, "waterway")
  local mid = straight[10]
  local port = create(surface, { name = "port", position = { mid.position.x + 2, mid.position.y }, direction = NORTH })
  check(port.connected_rail == mid, "port not connected to the bypass")
  return a, b, port, straight
end

-- Cargo Ships builds the bridge itself (script_raised_built): invisible
-- rails and invisible chain signals over line A (it replaces the
-- bridge_base, so create_entity returns nil).
local function bridge(surface)
  surface.create_entity { name = "bridge_base", position = { BX, BY }, direction = NORTH, force = force, raise_built = true }
  local signals = surface.find_entities_filtered { name = "invisible-chain-signal" }
  check(#signals == 8, "bridge has " .. #signals .. " signals, expected 8")
  return signals
end

local function rail_line(surface)
  local rails = {}
  for k = 1, 40 do
    rails[k] = create(surface, { name = "straight-rail", position = { BX - 6 - 2 * (k - 1), BY }, direction = EAST, raise_built = true })
  end
  return rails
end

local AREA = { left_top = { x = -95, y = -240 }, right_bottom = { x = 45, y = 40 } }

-- The whole scene, with direction evidence: a buoy on A (northbound) and a
-- rail signal on the rail line (westbound). A cargo ship (manual) sits on B.
local function scene(name)
  local s = new_surface(name)
  local a, b, port = waterway_loop(s)
  local bridge_signals = bridge(s)
  local rails = rail_line(s)
  local loc = end_toward(a[1], 0, -1).out_signal_location
  create(s, { name = "buoy", position = loc.position, direction = loc.direction })
  loc = end_toward(rails[#rails], -1, 0).out_signal_location
  create(s, { name = "rail-signal", position = loc.position, direction = loc.direction })
  create(s, { name = "cargo_ship", position = b[60].position, direction = defines.direction.south, raise_built = true })
  return { surface = s, a = a, b = b, port = port, bridge_signals = bridge_signals, rails = rails }
end

local function plan(surface, demolish)
  -- No train length: it is detected from the ship.
  return remote.call("auto-train-manager", "plan", surface.index, force.name, AREA, nil, nil, demolish)
end

local function execute(p, opts)
  return remote.call("auto-train-manager", "execute", nil, p, opts)
end

local function signal_name(pl)
  if pl.waterway then return pl.kind == "chain" and "chain_buoy" or "buoy" end
  return pl.kind == "chain" and "rail-chain-signal" or "rail-signal"
end

local function signal_at(surface, pl)
  for _, e in ipairs(surface.find_entities_filtered { type = { "rail-signal", "rail-chain-signal" }, position = pl.position }) do
    if e.direction == pl.direction then return e end
  end
end

local function on_bridge(position)
  return position.x > BX - 5.5 and position.x < BX + 7.5 and math.abs(position.y - BY) < 3
end

-- What the plan must look like on any layout of this scene.
local function check_plan(sc, p)
  local ship_tiles = 0
  for _, c in ipairs(sc.surface.find_entities_filtered { type = { "locomotive", "cargo-wagon", "fluid-wagon" } }) do
    ship_tiles = ship_tiles + c.prototype.connection_distance + c.prototype.joint_distance
  end
  check(p.length_info and p.length_info.source == "detected" and p.length_info.carriages == 2,
    "ship length not detected: " .. serpent.line(p.length_info))
  check(math.abs(p.train_length - ship_tiles - settings.global["atm-block-margin"].value) < 0.01,
    "block length " .. p.train_length .. " is not the ship's " .. ship_tiles)
  check(count(p.stops, function(stop) return stop == sc.port end) == 1, "the port is not a station of the plan")
  for _, r in ipairs(p.removals) do
    check(r.name ~= "invisible-chain-signal", "plan removes a bridge signal at " .. serpent.line(r.position))
  end
  for _, pl in ipairs(p.placements) do
    check(not on_bridge(pl.position), "placement on the bridge at " .. serpent.line(pl.position))
    -- The rail line is on land west of x = -3; everything else is waterway.
    local on_rails = pl.position.x < BX - 6 and math.abs(pl.position.y - BY) < 3
    check(pl.waterway == not on_rails, "wrong signal kind at " .. serpent.line(pl.position))
  end
  local buoys = count(p.placements, function(pl) return pl.waterway and pl.kind == "rail" end)
  local chain_buoys = count(p.placements, function(pl) return pl.waterway and pl.kind == "chain" end)
  local rail_signals = count(p.placements, function(pl) return not pl.waterway end)
  check(buoys >= 5 and chain_buoys >= 1, string.format("too few buoys %d / chain buoys %d", buoys, chain_buoys))
  check(rail_signals >= 2, "rail line not signalled: " .. rail_signals)
  print(string.format("CS-plan %s: %d buoys, %d chain buoys, %d rail signals, %d removals, %d kept, L = %g",
    sc.surface.name, buoys, chain_buoys, rail_signals, #p.removals, #p.kept_placements, p.train_length))
end

-- After a build: every placement stands as the right entity, attached to
-- track of its own kind; no rail signal on a waterway or buoy on a rail
-- anywhere; the bridge untouched; no ghosts and no landfill but `landfill`.
local function check_built(sc, p, landfill)
  local s = sc.surface
  for _, g in ipairs(s.find_entities_filtered { type = { "entity-ghost", "tile-ghost" } }) do
    error("ghost left: " .. (g.ghost_name or "?") .. " at " .. serpent.line(g.position))
  end
  for _, pl in ipairs(p.placements) do
    local e = signal_at(s, pl)
    check(e and e.name == signal_name(pl), "no " .. signal_name(pl) .. " built at " .. serpent.line(pl.position))
    check(#e.get_connected_rails() > 0, "signal attached to no rail at " .. serpent.line(pl.position))
  end
  for _, e in ipairs(s.find_entities_filtered { type = { "rail-signal", "rail-chain-signal" } }) do
    if e.name ~= "invisible-chain-signal" then
      local buoy = e.name == "buoy" or e.name == "chain_buoy"
      check(buoy == on_waterway(e), e.name .. " on the wrong track at " .. serpent.line(e.position))
    end
  end
  for _, e in ipairs(sc.bridge_signals) do check(e.valid, "bridge signal removed") end
  check(s.count_entities_filtered { name = "invisible-rail" } == 6, "bridge rails changed")
  check(s.count_tiles_filtered { name = "landfill" } == landfill, "landfill placed: "
    .. s.count_tiles_filtered { name = "landfill" })
end

local cases = {}

-- Bot mode with real construction robots. Before planning for real, the
-- scene gets: a buoy where the plan puts one (kept), a buoy where it puts a
-- chain buoy (upgraded), a stray chain buoy on plain track and a rail signal
-- on landfill beside B, as an older version built (both removed), and a
-- floating pole on a planned spot (demolished, as the plan may demolish).
cases.waterways_built_by_robots = function()
  local sc = scene("bots")
  local s = sc.surface
  local first = plan(s)
  check_plan(sc, first)
  local keep, swap, pole_spot
  for _, pl in ipairs(first.placements) do
    if pl.waterway and pl.position.x > 20 and pl.role == "mainline" then
      if not keep then keep = pl elseif not pole_spot and math.abs(pl.position.y - keep.position.y) > 30 then pole_spot = pl end
    end
    if pl.waterway and pl.kind == "chain" and not swap then swap = pl end
  end
  check(keep and swap and pole_spot, "first plan lacks mainline buoys on B or a chain buoy")
  local kept = create(s, { name = "buoy", position = keep.position, direction = keep.direction })
  local swapped = create(s, { name = "buoy", position = swap.position, direction = swap.direction })
  local planned = {}
  for _, pl in ipairs(first.placements) do planned[string.format("%g,%g", pl.position.x, pl.position.y)] = true end
  -- Two plain joints on B, between the kept buoy and the pole.
  local spare = {}
  for k = 1, #sc.b do
    local loc = end_toward(sc.b[k], 0, 1).out_signal_location
    local y = loc.position.y
    if not planned[string.format("%g,%g", loc.position.x, y)] and math.abs(y - keep.position.y) > 6
        and math.abs(y - pole_spot.position.y) > 6 and y < -60 and y > -200 then
      spare[#spare + 1] = loc
    end
  end
  local stray = create(s, { name = "chain_buoy", position = spare[1].position, direction = spare[1].direction })
  local old = spare[#spare]
  s.set_tiles({ { name = "landfill", position = old.position } })
  local wrong = create(s, { name = "rail-signal", position = old.position, direction = old.direction })
  check(on_waterway(wrong), "the old rail signal is not attached to the waterway")
  local pole = create(s, { name = "floating-electric-pole",
    position = { pole_spot.position.x - 0.5, pole_spot.position.y + 0.5 } })

  local p = plan(s, true)
  check_plan(sc, p)
  local function removed(e) return count(p.removals, function(r) return r == e end) == 1 end
  check(not removed(kept) and count(p.kept_placements, function(pl)
    return pl.position.x == keep.position.x and pl.position.y == keep.position.y end) == 1, "matching buoy not kept")
  check(removed(swapped), "buoy on a chain buoy spot not replaced")
  check(removed(stray), "stray chain buoy on plain track not removed")
  check(removed(wrong), "rail signal on the waterway not removed")
  check(count(p.placements, function(pl) return pl.position.x == old.position.x and pl.position.y == old.position.y end) == 0,
    "buoy planned on landfill")
  check(count(p.demolitions, function(e) return e == pole end) == 1, "floating pole on a buoy spot not demolished")

  local port = create(s, { name = "atm-test-roboport", position = { -20, -100 } })
  port.get_inventory(defines.inventory.roboport_robot).insert { name = "atm-test-robot", count = 100 }
  local chest = create(s, { name = "storage-chest", position = { -17, -100 } })
  for _, item in ipairs({ "buoy", "chain_buoy", "rail-signal", "rail-chain-signal", "landfill" }) do
    chest.insert { name = item, count = 200 }
  end
  check(execute(p), "bot mode should return a job id")
  check(swapped.to_be_upgraded(), "buoy on a chain buoy spot not ordered upgraded")
  return { { delay = 1500, fn = function()
    check_built(sc, p, 1)
    check(kept.valid, "kept buoy was rebuilt")
    for _, e in ipairs({ swapped, stray, wrong, pole }) do check(not e.valid, "removal left standing") end
  end } }
end

-- Instant mode: same scene, no robots, nothing covered with landfill.
cases.waterways_instant = function()
  local sc = scene("instant")
  local p = plan(sc.surface)
  check_plan(sc, p)
  check(execute(p, { instant = true }) == nil, "instant mode should not create a job")
  check_built(sc, p, 0)
end

-- Robot survey (DESIGN.md "Cargo Ships"): a buoy ghost on every signal
-- location of every waterway type in every direction, one lone waterway per
-- cell on deep water, built by real robots. Robots refuse the alternative
-- locations of half-diagonal and curved-a waterways, as for rails
-- (rail_graph.alternative_spots_usable), and build all others. Ghosts left
-- unbuilt are placed once more: in a bulk survey robots never take up a few
-- (rails too, different ones each run), and a new ghost there is built.
local SURVEY_TYPES = { "straight-waterway", "half-diagonal-waterway", "curved-waterway-a", "curved-waterway-b",
  "legacy-straight-waterway", "legacy-curved-waterway" }
local REFUSED_ALTERNATIVES = { ["half-diagonal-waterway"] = true, ["curved-waterway-a"] = true }
local LOCATION_FIELDS = { "out_signal_location", "in_signal_location",
  "alternative_out_signal_location", "alternative_in_signal_location" }

cases.buoy_spots_survey = function()
  local s = game.create_surface("cs-survey", { width = 512, height = 512 })
  s.request_to_generate_chunks({ 0, 0 }, 8)
  s.force_generate_chunk_requests()
  local tiles = {}
  for x = -128, 127 do
    for y = -128, 127 do
      tiles[#tiles + 1] = { name = (math.abs(x) < 6 and math.abs(y) < 6) and "lab-dark-1" or "deepwater", position = { x, y } }
    end
  end
  s.set_tiles(tiles)
  for _, e in ipairs(s.find_entities({ { -128, -128 }, { 128, 128 } })) do e.destroy() end
  local port = create(s, { name = "atm-test-roboport", position = { 0, 0 } })
  port.get_inventory(defines.inventory.roboport_robot).insert { name = "atm-test-robot", count = 100 }
  create(s, { name = "storage-chest", position = { 3, 3 } }).insert { name = "buoy", count = 1000 }

  local spots, cell = {}, 0
  for _, name in ipairs(SURVEY_TYPES) do
    for dir = 0, 15 do
      cell = cell + 1
      local cx, cy = ((cell - 1) % 10) * 20 - 95, math.floor((cell - 1) / 10) * 20 - 95
      if math.abs(cx) < 15 and math.abs(cy) < 15 then cx = cx + 30 end
      local rail
      for _, off in ipairs({ { 0, 0 }, { 1, 1 }, { 1, 0 }, { 0, 1 } }) do
        rail = rail or s.create_entity { name = name, position = { cx + off[1], cy + off[2] }, direction = dir, force = force }
      end
      if rail and rail.direction ~= dir then
        rail.destroy() -- a direction this type does not have (it was turned)
      elseif rail then
        for _, rail_end in ipairs({ FRONT, BACK }) do
          for _, field in ipairs(LOCATION_FIELDS) do
            local loc = rail.get_rail_end(rail_end)[field]
            if loc then
              spots[#spots + 1] = { name = name, field = field, loc = loc,
                refused = REFUSED_ALTERNATIVES[name] and field:find("^alternative") ~= nil }
            end
          end
        end
      end
    end
  end
  local function place(spot)
    spot.ghost = create(s, { name = "entity-ghost", inner_name = "buoy", position = spot.loc.position, direction = spot.loc.direction })
  end
  local function built(spot)
    if spot.ghost.valid then return false end
    for _, e in ipairs(s.find_entities_filtered { name = "buoy", position = spot.loc.position }) do
      if e.direction == spot.loc.direction then return true end
    end
    return false
  end
  return {
    { delay = 10, fn = function() for _, spot in ipairs(spots) do place(spot) end end },
    { delay = 2500, fn = function()
      for _, spot in ipairs(spots) do
        if not built(spot) then
          spot.ghost.destroy()
          place(spot)
        end
      end
    end },
    { delay = 1200, fn = function()
      local refused, total = 0, 0
      for _, spot in ipairs(spots) do
        total = total + 1
        if not built(spot) then refused = refused + 1 end
        check(built(spot) ~= spot.refused, string.format("%s %s at %s: robots %s", spot.name, spot.field,
          serpent.line(spot.loc.position), built(spot) and "built it" or "refused it"))
      end
      print(string.format("CS-survey %d buoy locations, %d refused by robots", total, refused))
    end },
  }
end

local CASE_ORDER = { "waterways_built_by_robots", "waterways_instant", "buoy_spots_survey" }

local running = {}
local started, ran_done = false, false

local function report(name, ok, err)
  if ok then print("ATM-TEST PASS " .. name) else print("ATM-TEST FAIL " .. name .. ": " .. tostring(err)) end
end

script.on_event(defines.events.on_tick, function(event)
  if not started then
    started = true
    force = game.forces.player
    for _, name in ipairs(CASE_ORDER) do
      local ok, res = pcall(cases[name])
      if ok and res and #res > 0 then
        running[#running + 1] = { name = name, steps = res, next_tick = event.tick + res[1].delay }
      else
        report(name, ok, res)
      end
    end
  else
    for i = #running, 1, -1 do
      local r = running[i]
      if event.tick >= r.next_tick then
        local ok, err = pcall(table.remove(r.steps, 1).fn)
        if not ok or #r.steps == 0 then
          report(r.name, ok, err)
          table.remove(running, i)
        else
          r.next_tick = event.tick + r.steps[1].delay
        end
      end
    end
  end
  if #running == 0 and started and not ran_done then
    ran_done = true
    print("ATM-TEST DONE")
  end
end)
