-- Headless test cases. Each case builds a layout on its own surface, plans it
-- through the remote interface and checks the important properties.
local FRONT = defines.rail_direction.front
local BACK = defines.rail_direction.back
local NORTH = defines.direction.north
local L = 30

local force

local function new_surface(name)
  local surface = game.create_surface("atm-" .. name, { width = 512, height = 512 })
  surface.request_to_generate_chunks({ 0, 0 }, 8)
  surface.force_generate_chunk_requests()
  -- Flat lab floor where cases build: generated water, cliffs and rocks would
  -- block signal ghosts from being revived.
  local tiles = {}
  for x = -64, 63 do
    for y = -224, 31 do tiles[#tiles + 1] = { name = "lab-dark-1", position = { x, y } } end
  end
  surface.set_tiles(tiles)
  for _, e in ipairs(surface.find_entities({ { -64, -224 }, { 64, 32 } })) do e.destroy() end
  return surface
end

local function create(surface, spec)
  spec.force = force
  local entity = surface.create_entity(spec)
  assert(entity, "failed to create " .. spec.name .. " at " .. serpent.line(spec.position))
  return entity
end

-- North-bound straight line of `count` rails starting south of y = y0.
local function line(surface, x, y0, count, name)
  local rails = {}
  for k = 1, count do
    rails[k] = create(surface, { name = name or "straight-rail", position = { x, y0 - 2 * k + 1 }, direction = NORTH })
  end
  return rails
end

local function signal_at(surface, loc, name)
  return create(surface, { name = name or "rail-signal", position = loc.position, direction = loc.direction, rail_layer = loc.rail_layer })
end

-- The rail end whose location is furthest along (dx, dy).
local function end_toward(rail, dx, dy)
  local f, b = rail.get_rail_end(FRONT), rail.get_rail_end(BACK)
  local function score(e) return e.location.position.x * dx + e.location.position.y * dy end
  if score(f) >= score(b) then return f end
  return b
end

-- Extends from a rail end by one piece: turn = 0 straight, -1 left, +1 right.
local function extend(surface, rail_end, turn)
  local want = (rail_end.location.direction + turn) % 16
  for _, ext in ipairs(rail_end.get_rail_extensions("rail")) do
    if ext.goal.direction == want and ext.name ~= "rail-ramp" then
      local rail = create(surface, { name = ext.name, position = ext.position, direction = ext.direction })
      for _, e in ipairs({ FRONT, BACK }) do
        local re = rail.get_rail_end(e)
        local p = re.location.position
        if p.x == ext.goal.position.x and p.y == ext.goal.position.y then return re, rail end
      end
    end
  end
  error("no extension for turn " .. turn)
end

local function extend_all(surface, rail_end, turns)
  for _, t in ipairs(turns) do rail_end = extend(surface, rail_end, t) end
  return rail_end
end

-- Builds a parallel lane to the right of a north-bound mainline: forks at
-- `fork_end`, runs `lane_rails` straight pieces, merges back. Returns the
-- merge joint position.
local function bypass(surface, fork_end, lane_rails)
  local e = extend_all(surface, fork_end, { 1, 1, -1, -1 })
  for _ = 1, lane_rails do e = extend(surface, e, 0) end
  e = extend_all(surface, e, { -1, -1, 1, 1 })
  return e.location.position
end

local function area(x0, y0, x1, y1) return { left_top = { x = x0, y = y0 }, right_bottom = { x = x1, y = y1 } } end

local function plan(surface, a, length, demolish)
  -- The cases check junction zones: group junctions closer than a train.
  return remote.call("auto-train-manager", "plan", surface.index, force.name, a, length or L, { zone_gap = length or L }, demolish)
end

local function count(list, pred)
  local n = 0
  for _, v in ipairs(list) do if pred(v) then n = n + 1 end end
  return n
end

local function has_warning(p, kind)
  return count(p.warnings, function(w) return w.kind == kind end) > 0
end

local function check(cond, msg)
  if not cond then error(msg, 2) end
end

-- Every planned placement must be buildable by robots (script placement
-- accepts spots they are refused) and attach to a rail.
local function check_buildable(surface, p)
  for _, e in ipairs(p.removals) do e.destroy() end
  local built = {}
  for _, pl in ipairs(p.placements) do
    local name = pl.kind == "chain" and "rail-chain-signal" or "rail-signal"
    check(pl.rail_layer ~= defines.rail_layer.ground or surface.can_place_entity { name = name, position = pl.position,
      direction = pl.direction, force = force, build_check_type = defines.build_check_type.ghost_revive },
      "robots cannot build placement at " .. serpent.line(pl.position))
  end
  for _, pl in ipairs(p.placements) do
    local name = pl.kind == "chain" and "rail-chain-signal" or "rail-signal"
    local ok = surface.create_entity{ name = name, position = pl.position, direction = pl.direction, rail_layer = pl.rail_layer, force = force }
    check(ok, "placement not buildable at " .. serpent.line(pl.position))
    built[#built + 1] = ok
  end
  for _, e in ipairs(built) do
    check(#e.get_connected_rails() > 0, "placement attached to no rail at " .. serpent.line(e.position))
  end
end

local function check_spacing(placements, label)
  table.sort(placements, function(a, b) return a.position.y > b.position.y end)
  for k = 2, #placements do
    local gap = placements[k - 1].position.y - placements[k].position.y
    check(gap >= L - 0.01 and gap <= L + 2.01, label .. ": spacing " .. gap)
  end
end

-- Placements within 10 tiles of a junction joint at y. The lines run north,
-- so entry signals sit upstream (larger y) and must be `entry_kind`; exit
-- signals sit downstream and must be rail signals.
local function check_junction(p, jy, entry_kind, entries, exits, label)
  local n_in, n_out = 0, 0
  for _, pl in ipairs(p.placements) do
    local dy = pl.position.y - jy
    if math.abs(dy) <= 10 then
      if dy > 0 then
        n_in = n_in + 1
        check(pl.kind == entry_kind, label .. ": entry at y=" .. pl.position.y .. " is " .. pl.kind)
      else
        n_out = n_out + 1
        check(pl.kind == "rail", label .. ": exit at y=" .. pl.position.y .. " is " .. pl.kind)
      end
    end
  end
  check(n_in == entries and n_out == exits,
    string.format("%s: expected %d entries/%d exits, got %d/%d", label, entries, exits, n_in, n_out))
end

local cases = {}

cases.straight_line = function()
  local s = new_surface("straight")
  local rails = line(s, 1, 0, 100)
  signal_at(s, rails[1].get_rail_end(FRONT).out_signal_location, "rail-chain-signal")
  local p = plan(s, area(-5, -205, 5, 5))
  check(#p.removals == 1, "existing chain signal on plain track should be removed, got " .. #p.removals)
  check(#p.placements >= 5, "too few mainline signals: " .. #p.placements)
  check(count(p.placements, function(pl) return pl.kind == "rail" and pl.position.x > 1 end) == #p.placements,
    "mainline signals must be rail signals on the right of travel")
  check_spacing(p.placements, "straight")
  check_buildable(s, p)
end

-- Fewer changes: rail signals already on plain track stay (wherever a
-- signal may go), and new ones only fill long gaps.
cases.existing_signals_kept = function()
  local s = new_surface("existing")
  local rails = line(s, 1, 0, 100)
  local old = {}
  for _, k in ipairs({ 1, 13, 40, 52 }) do
    old[#old + 1] = signal_at(s, rails[k].get_rail_end(FRONT).out_signal_location)
  end
  local p = plan(s, area(-5, -205, 5, 5))
  check(#p.removals == 0, "existing rail signals on plain track should stay, removed " .. #p.removals)
  check(#p.kept_placements == #old, "expected " .. #old .. " kept, got " .. #p.kept_placements)
  -- Rails are 2 tiles: kept signals at 2, 26, 80 and 104 tiles; new ones
  -- only where the gap is at least L, and not just before a kept one.
  for _, pl in ipairs(p.placements) do
    for _, o in ipairs(old) do
      local ahead = pl.position.y - o.position.y -- > 0: the kept one comes later (trains run north)
      check(not (ahead > 0 and ahead <= L / 2), "new signal right before a kept one at " .. serpent.line(pl.position))
    end
  end
  check(#p.placements >= 2, "the long gaps should get new signals, got " .. #p.placements)
  check_buildable(s, p)
end

cases.fork_merge = function()
  local s = new_surface("fork")
  local rails = line(s, 1, 0, 80)
  signal_at(s, rails[1].get_rail_end(FRONT).out_signal_location)
  local fork_y = -40
  local merge = bypass(s, rails[20].get_rail_end(FRONT), 20)
  check(merge.x == 1, "bypass did not return to the mainline: " .. serpent.line(merge))
  local p = plan(s, area(-10, -170, 20, 5))
  check(p.stats.clusters == 2, "expected 2 clusters, got " .. p.stats.clusters)
  check_junction(p, fork_y, "chain", 1, 2, "fork")
  check_junction(p, merge.y, "chain", 2, 1, "merge")
  check(not has_warning(p, "short_exit"), "unexpected short_exit")
  check_buildable(s, p)
end

cases.crossing = function()
  local s = new_surface("crossing")
  local ns = line(s, 1, 0, 50)
  signal_at(s, ns[1].get_rail_end(FRONT).out_signal_location)
  local ew = {}
  for k = 1, 50 do
    ew[k] = create(s, { name = "straight-rail", position = { -49 + 2 * (k - 1), -49 }, direction = defines.direction.east })
  end
  signal_at(s, end_toward(ew[1], 1, 0).out_signal_location)
  local p = plan(s, area(-55, -105, 55, 5))
  check(p.stats.clusters == 1, "expected 1 crossing cluster, got " .. p.stats.clusters)
  local near = {}
  for _, pl in ipairs(p.placements) do
    if math.abs(pl.position.x - 1) <= 6 and math.abs(pl.position.y + 49) <= 6 then near[#near + 1] = pl end
  end
  check(count(near, function(pl) return pl.kind == "chain" end) == 2, "expected 2 chain signals into the crossing")
  check(count(near, function(pl) return pl.kind == "rail" end) == 2, "expected 2 rail signals out of the crossing")
  check_buildable(s, p)
end

-- Branch of `turns` then `straights` straight pieces from a rail end; returns the last rail.
local function branch(surface, rail_end, turns, straights)
  local e, rail = extend_all(surface, rail_end, turns), nil
  for _ = 1, straights do e, rail = extend(surface, e, 0) end
  return rail
end

-- Right-hand double track running north-south (x=1 southbound, x=7
-- northbound) with a double track joining from the west: two of the four
-- curves cross the far straight, as in a typical T junction. Every piece of
-- it must be one zone: chain in, rail out, and chain signals between its
-- forks, merges and crossings.
cases.t_junction_crossing_curves = function()
  local s = new_surface("tjunction")
  local south, north = line(s, 1, 0, 80), line(s, 7, 0, 80)
  signal_at(s, end_toward(south[80], 0, 1).out_signal_location)
  signal_at(s, north[1].get_rail_end(FRONT).out_signal_location)
  local function at(rails, y) -- rail whose centre is at y
    for _, r in ipairs(rails) do if r.position.y == y then return r end end
  end
  -- Leaving west: southbound turns right, northbound turns left across x=1.
  local out_south = branch(s, end_toward(at(south, -51), 0, 1), { 1, 1, 1, 1 }, 12)
  local out_north = branch(s, end_toward(at(north, -91), 0, -1), { -1, -1, -1, -1 }, 12)
  -- Joining from the west (built outward from the joint).
  local in_south = branch(s, end_toward(at(south, -81), 0, -1), { -1, -1, -1, -1 }, 12)
  local in_north = branch(s, end_toward(at(north, -61), 0, 1), { 1, 1, 1, 1 }, 12)
  for _, r in ipairs({ out_south, out_north }) do signal_at(s, end_toward(r, -1, 0).out_signal_location) end
  for _, r in ipairs({ in_south, in_north }) do signal_at(s, end_toward(r, 1, 0).out_signal_location) end

  local p = plan(s, area(-45, -170, 20, 5))
  check(#p.warnings == 0, "unexpected warnings: " .. serpent.line(p.warnings))
  check(p.stats.clusters == 1, "expected one junction zone, got " .. p.stats.clusters)
  local entries = count(p.placements, function(pl) return pl.role == "entry" end)
  local exits = count(p.placements, function(pl) return pl.role == "exit" end)
  check(entries == 4 and exits == 4, string.format("expected 4 entries/4 exits, got %d/%d", entries, exits))
  for _, pl in ipairs(p.placements) do
    check((pl.kind == "chain") == (pl.role == "entry" or pl.role == "internal"),
      pl.role .. " placement is a " .. pl.kind .. " signal")
  end
  local internal = count(p.placements, function(pl) return pl.role == "internal" end)
  check(internal >= 4, "expected the zone split between its junctions, got " .. internal .. " internal signals")
  for i, a in ipairs(p.placements) do
    for j = i + 1, #p.placements do
      local b = p.placements[j]
      local dx, dy = a.position.x - b.position.x, a.position.y - b.position.y
      check(a.direction ~= b.direction or dx * dx + dy * dy > 16,
        "signals clumped at " .. serpent.line(a.position) .. " and " .. serpent.line(b.position))
    end
  end
  check_buildable(s, p)
end

-- A south-bound station siding that ends in a crossover (curve, half
-- diagonal, curve) onto the main line, with its stop right before the
-- crossover, as on the user's save. The siding's own spots are taken by the
-- stop, and the half diagonal's alternative spots are listed by the rail API
-- but robots never build there.
cases.siding_crossover = function()
  local s = new_surface("crossover")
  local main = line(s, 1, 0, 60)
  signal_at(s, end_toward(main[60], 0, 1).out_signal_location)
  local e = extend_all(s, main[20].get_rail_end(FRONT), { 1, 0, -1 })
  check(e.location.position.x == 5, "crossover should end beside the main line, ends at " .. serpent.line(e.location.position))
  local top
  for _ = 1, 15 do e, top = extend(s, e, 0) end
  signal_at(s, end_toward(top, 0, 1).out_signal_location)
  create(s, { name = "train-stop", position = { 3, top.position.y + 27 }, direction = defines.direction.south })
  local p = remote.call("auto-train-manager", "plan", s.index, force.name, area(-10, -125, 15, 5), L, { zone_gap = 8 })
  check(#p.placements > 0, "nothing planned")
  check_buildable(s, p)
end

cases.station_stacker = function()
  local s = new_surface("stacker")
  local rails = line(s, 1, 0, 90)
  signal_at(s, rails[1].get_rail_end(FRONT).out_signal_location)
  local fork_y = -20
  local merge = bypass(s, rails[10].get_rail_end(FRONT), 3)
  -- Station 40 tiles after the merge; the line dead-ends further north.
  local stop_rail_y = merge.y - 41
  create(s, { name = "train-stop", position = { 3, stop_rail_y }, direction = NORTH })
  -- Lanes are about 24 tiles between usable joints (the joints where the
  -- bypass curves leave and rejoin cannot take signals): shorter than this
  -- train, but longer than half of it, so they stay stacker lanes.
  local length = 40
  local p = plan(s, area(-10, -185, 20, 5), length)
  check_junction(p, fork_y, "chain", 1, 2, "stacker fork")
  -- Stacker lane exits (merge entries) are rail signals.
  check_junction(p, merge.y, "rail", 2, 1, "stacker merge")
  check(has_warning(p, "short_stacker_lane"), "short stacker lanes should be warned")
  local stop_end = stop_rail_y - 1
  for _, pl in ipairs(p.placements) do
    local before = pl.position.y - stop_end
    check(not (before > 0.5 and before < length and pl.position.y < merge.y - 3),
      "mainline signal within L before the station at y=" .. pl.position.y)
  end
  check_buildable(s, p)
end

-- A station siding beside the line between a fork and a merge, both
-- shorter than the train, so they form one zone. The siding must be its
-- own block (signals at both ends): a train at the station must not hold
-- the line beside it.
cases.station_siding_in_zone = function()
  local s = new_surface("siding")
  local rails = line(s, 1, 0, 90)
  signal_at(s, rails[1].get_rail_end(FRONT).out_signal_location)
  bypass(s, rails[10].get_rail_end(FRONT), 6)
  create(s, { name = "train-stop", position = { 11, -43 }, direction = NORTH })
  local p = plan(s, area(-10, -185, 25, 5), 60)
  -- By the joint each signal guards: the line's joints are at x = 1.
  local on_siding = count(p.placements, function(pl) return pl.joint.position.x > 1.5 end)
  local on_line = count(p.placements, function(pl)
    return pl.joint.position.x < 1.5 and pl.position.y < -20 and pl.position.y > -70 end)
  check(on_siding >= 2 and on_line >= 2, string.format(
    "siding and line need their own blocks: %d signals on the siding, %d on the line; %s",
    on_siding, on_line, serpent.line(p.placements)))
  check_buildable(s, p)
end

cases.two_way_skipped = function()
  local s = new_surface("twoway")
  local rails = line(s, 1, 0, 40)
  local e = rails[10].get_rail_end(FRONT)
  signal_at(s, e.out_signal_location)
  signal_at(s, e.in_signal_location)
  local p = plan(s, area(-5, -85, 5, 5))
  check(#p.placements == 0 and #p.removals == 0, "two-way track must be left untouched")
  check(#p.rails == 0, "two-way rails must not be processed")
  check(has_warning(p, "two_way"), "two_way warning missing")
end

-- Every signal inside the selection is removed, edges included; new
-- signals close the selection off where track enters and leaves it. A
-- signal just outside the selection is left alone.
cases.edge_signals_replaced = function()
  local s = new_surface("edge")
  local rails = line(s, 1, 0, 100)
  -- Selection covers rails 26..75 (northbound); joints at y=-50 and y=-150 are edges.
  local outside = signal_at(s, rails[25].get_rail_end(FRONT).out_signal_location) -- y=-49.5
  local edge = signal_at(s, rails[75].get_rail_end(FRONT).out_signal_location)    -- y=-149.5
  -- A chain signal on plain track is wrong (a rail signal there would stay).
  local mid = signal_at(s, rails[45].get_rail_end(FRONT).out_signal_location, "rail-chain-signal")
  local p = plan(s, area(-5, -150, 5, -50))
  check(count(p.removals, function(r) return r == mid end) == 1, "interior signal should be removed")
  check(count(p.removals, function(r) return r == edge end) == 1, "edge signal inside the selection should be removed")
  check(count(p.removals, function(r) return r == outside end) == 0, "signal outside the selection removed")
  local leaving = count(p.placements, function(pl) return pl.role == "boundary" and pl.position.y < -148 end)
  check(leaving == 1, "expected a new signal where the track leaves the selection, got " .. leaving)
  for _, pl in ipairs(p.placements) do
    check(pl.position.y < -50, "placement on the signal outside the selection: y=" .. pl.position.y)
  end
  check_buildable(s, p)
  check(outside.valid, "signal outside the selection destroyed")
end

-- A signal just outside the selection, on the rail across the joint where
-- the track leaves it, already closes the selection off: the engine takes
-- one signal per joint there, so a new one beside it would guard nothing.
cases.edge_beside_outside_signal = function()
  local s = new_surface("edge-beside")
  local rails = line(s, 1, 0, 100)
  local leaving = rails[75].get_rail_end(FRONT).out_signal_location -- y=-149.5, inside
  local across = rails[76].get_rail_end(BACK).in_signal_location    -- y=-150.5, outside
  check(across.direction == leaving.direction, "test layout: signal across the joint faces another way")
  local outside = signal_at(s, across)
  signal_at(s, rails[50].get_rail_end(FRONT).out_signal_location) -- gives the track its direction
  local p = plan(s, area(-5, -150, 5, -50))
  check(count(p.placements, function(pl) return pl.position.y < -148 end) == 0,
    "new signal beside the one across the joint")
  check(count(p.removals, function(r) return r == outside end) == 0, "signal outside the selection removed")
  check_buildable(s, p)
end

-- An edge spot taken by another entity (a pole where track leaves, one on
-- the outside rail's spot where it enters): the edge still gets a signal,
-- on the inside rail's spot at the joint or a joint further in.
cases.occupied_edge_spots = function()
  local s = new_surface("occupied-edge")
  local rails = line(s, 1, 0, 100)
  signal_at(s, rails[50].get_rail_end(FRONT).out_signal_location) -- gives the track its direction
  local leaving = rails[75].get_rail_end(FRONT).out_signal_location -- y=-149.5
  local entering = rails[25].get_rail_end(FRONT).out_signal_location -- y=-49.5, outside
  create(s, { name = "small-electric-pole", position = leaving.position })
  create(s, { name = "small-electric-pole", position = entering.position })
  local p = plan(s, area(-5, -150, 5, -50))
  local function edge_between(y0, y1)
    return count(p.placements, function(pl)
      return pl.role == "boundary" and pl.position.y > y0 and pl.position.y < y1
    end)
  end
  check(edge_between(-148, -130) == 1, "no edge signal moved inward where track leaves")
  check(edge_between(-52, -50) == 1, "no edge signal on the inside rail where track enters")
  check_buildable(s, p)
end

-- Signal spots taken by other entities (belts, inserters, poles...) are
-- not used: bots could never build a signal there.
cases.occupied_signal_spots = function()
  local s = new_surface("occupied")
  local rails = line(s, 1, 0, 80)
  signal_at(s, rails[1].get_rail_end(FRONT).out_signal_location, "rail-chain-signal")
  bypass(s, rails[20].get_rail_end(FRONT), 20)
  local a = area(-10, -170, 20, 5)
  local first = plan(s, a)
  local blockers = { "transport-belt", "underground-belt", "inserter", "small-electric-pole" }
  local taken = {}
  for i, pl in ipairs(first.placements) do
    create(s, { name = blockers[i % #blockers + 1], position = pl.position })
    taken[string.format("%g,%g", pl.position.x, pl.position.y)] = true
  end
  local p = plan(s, a)
  check(#p.placements > 0, "no placements left")
  for _, pl in ipairs(p.placements) do
    check(not taken[string.format("%g,%g", pl.position.x, pl.position.y)],
      "placement on an occupied spot at " .. serpent.line(pl.position))
  end
end

cases.elevated_line = function()
  local s = new_surface("elevated")
  local rails = line(s, 1, 0, 60, "elevated-straight-rail")
  signal_at(s, rails[1].get_rail_end(FRONT).out_signal_location)
  local p = plan(s, area(-5, -125, 5, 5))
  check(#p.placements >= 3, "too few elevated mainline signals: " .. #p.placements)
  check(count(p.placements, function(pl) return pl.rail_layer == defines.rail_layer.elevated end) == #p.placements,
    "elevated placements must be on the elevated layer")
  check_spacing(p.placements, "elevated")
  check_buildable(s, p)
end

-- Ground line up a ramp onto an elevated line, with a station right before
-- the ramp taking the last ground rail's spots, as on the user's save. The
-- spots at the foot of the ramp are listed by the rail API, but robots never
-- build there.
cases.ramp_line = function()
  local s = new_surface("ramp")
  local ground = line(s, 1, 0, 30)
  signal_at(s, ground[1].get_rail_end(FRONT).out_signal_location)
  create(s, { name = "train-stop", position = { 3, -59 }, direction = NORTH })
  create(s, { name = "rail-ramp", position = { 1, -68 }, direction = NORTH })
  line(s, 1, -76, 30, "elevated-straight-rail")
  local p = plan(s, area(-5, -140, 5, 5))
  check(#p.placements > 0, "nothing planned")
  check_buildable(s, p)
end

-- One-way mainline with a two-way spur (signals facing both ways on it):
-- the spur must not stop the mainline from being planned.
cases.two_way_spur = function()
  local s = new_surface("spur")
  local rails = line(s, 1, 0, 80)
  signal_at(s, rails[1].get_rail_end(FRONT).out_signal_location)
  local e, spur = extend_all(s, rails[30].get_rail_end(FRONT), { 1, 1, -1, -1 }), {}
  for k = 1, 10 do e, spur[k] = extend(s, e, 0) end
  local mid = spur[5].get_rail_end(FRONT)
  local inner = { signal_at(s, mid.out_signal_location), signal_at(s, mid.in_signal_location) }
  local p = plan(s, area(-10, -170, 30, 5))
  local processed = {}
  for _, r in ipairs(p.rails) do processed[r.unit_number] = true end
  for _, r in ipairs(rails) do check(processed[r.unit_number], "mainline rail skipped at y=" .. r.position.y) end
  for _, r in ipairs(spur) do check(not processed[r.unit_number], "two-way spur rail processed as one-way") end
  -- The spur is one block: a pair where it leaves the line (chain in, and
  -- a signal out), its own signals gone.
  check(has_warning(p, "two_way_block"), "two_way_block warning missing")
  check(count(p.placements, function(pl) return pl.role == "two_way_entry" and pl.kind == "chain" end) == 1,
    "expected one chain signal into the spur")
  check(count(p.placements, function(pl) return pl.role == "two_way_exit" end) == 1, "expected one signal out of the spur")
  for _, sg in ipairs(inner) do
    check(count(p.removals, function(r) return r == sg end) == 1, "signal inside the two-way spur not removed")
  end
  check(count(p.placements, function(pl) return pl.position.x > 1 and pl.position.x < 3 end) >= 3,
    "mainline signals missing")
  check_buildable(s, p)
end

local function point_segment_distance(p, a, b)
  local dx, dy = b.x - a.x, b.y - a.y
  local t = ((p.x - a.x) * dx + (p.y - a.y) * dy) / (dx * dx + dy * dy)
  t = math.max(0, math.min(1, t))
  local x, y = a.x + t * dx - p.x, a.y + t * dy - p.y
  return math.sqrt(x * x + y * y)
end

local function distance_to_track(pos, track)
  local best = math.huge
  for _, r in ipairs(track) do
    local a = r.get_rail_end(FRONT).location.position
    local b = r.get_rail_end(BACK).location.position
    best = math.min(best, point_segment_distance(pos, a, b))
  end
  return best
end

-- Unsignalled right-hand double track, straight then diagonal. Each track's
-- signals must sit on the right of its travel, i.e. outside the pair.
cases.double_track_drive_side = function()
  local s = new_surface("double")
  local tracks = {}
  for k, x in ipairs({ 1, 5 }) do
    local track = line(s, x, 0, 20)
    local e = extend_all(s, end_toward(track[20], 0, -1), { 1, 1 })
    for _ = 1, 30 do
      local rail
      e, rail = extend(s, e, 0)
      track[#track + 1] = rail
    end
    tracks[k] = track
  end
  local p = plan(s, area(-10, -150, 120, 5))
  check(#p.warnings == 0, "unexpected warnings: " .. #p.warnings)
  local per_track, diagonal = { 0, 0 }, { 0, 0 }
  for _, pl in ipairs(p.placements) do
    local d1, d2 = distance_to_track(pl.position, tracks[1]), distance_to_track(pl.position, tracks[2])
    local own, other = math.min(d1, d2), math.max(d1, d2)
    local k = (d1 < d2) and 1 or 2
    check(other > own + 2, "signal between the tracks at " .. serpent.line(pl.position))
    per_track[k] = per_track[k] + 1
    if pl.position.y < -50 then diagonal[k] = diagonal[k] + 1 end
  end
  check(per_track[1] >= 2 and per_track[2] >= 2, "signals per track: " .. serpent.line(per_track))
  check(diagonal[1] >= 1 and diagonal[2] >= 1, "diagonal signals per track: " .. serpent.line(diagonal))
  -- East track runs north under right-hand traffic.
  check(count(p.placements, function(pl) return pl.position.y > -38 and pl.position.x > 5 end) >= 1,
    "northbound signals should be east of the east track")
  check_buildable(s, p)
end

-- Unsignalled single track: only an automatic train tells the direction.
cases.train_direction = function()
  local s = new_surface("train")
  line(s, 1, 0, 80)
  local a = area(-5, -165, 5, 5)
  local p = plan(s, a)
  check(#p.placements == 0 and has_warning(p, "unknown_direction"), "no evidence should mean unknown")
  local loco = create(s, { name = "locomotive", position = { 1, -100 }, direction = defines.direction.south })
  loco.train.manual_mode = false
  p = plan(s, a)
  check(#p.warnings == 0, "unexpected warnings with a train")
  check(#p.placements >= 3, "too few signals: " .. #p.placements)
  check(count(p.placements, function(pl) return pl.position.x < 1 end) == #p.placements,
    "southbound signals must be west of the track")
  loco.train.manual_mode = true
  check(#plan(s, a).placements == 0, "manual trains must be ignored")
end

local function signal_name(pl) return pl.kind == "chain" and "rail-chain-signal" or "rail-signal" end

local function real_signal_at(surface, pl)
  for _, e in ipairs(surface.find_entities_filtered { name = signal_name(pl), position = pl.position }) do
    if e.direction == pl.direction then return e end
  end
end

local function execute(p, opts)
  return remote.call("auto-train-manager", "execute", nil, p, opts)
end

-- A test roboport (tests/atm-test/data.lua) at `position` with fast robots
-- and every item a plan may need, so real construction robots build it.
local function robot_network(surface, position)
  local port = create(surface, { name = "atm-test-roboport", position = position })
  port.get_inventory(defines.inventory.roboport_robot).insert { name = "atm-test-robot", count = 50 }
  local chest = create(surface, { name = "storage-chest", position = { position.x + 3, position.y } })
  for _, name in ipairs({ "rail-signal", "rail-chain-signal", "landfill" }) do chest.insert { name = name, count = 200 } end
  return port
end

-- Steps for a case: after `delay` ticks every placement must have been built
-- by the robots (no ghost left) and attach to a rail.
local function robots_built(surface, p, delay)
  return { delay = delay, fn = function()
    for _, g in ipairs(surface.find_entities_filtered { type = "entity-ghost" }) do
      error("robots left a ghost: " .. g.ghost_name .. " at " .. serpent.line(g.position))
    end
    for _, pl in ipairs(p.placements) do
      local e = real_signal_at(surface, pl)
      check(e, "no signal built at " .. serpent.line(pl.position))
      check(#e.get_connected_rails() > 0, "built signal attached to no rail at " .. serpent.line(pl.position))
    end
  end }
end

-- Ground line up a ramp, along elevated track and down a second ramp.
-- Every signal spot on a rail ramp (both ends, either layer) is listed by
-- the rail API and accepted by script placement, but construction robots
-- never build there: the plan must use the neighbouring rails' spots.
cases.ramps_built_by_robots = function()
  local s = new_surface("ramp-robots")
  local ground = line(s, 1, 0, 30)
  signal_at(s, ground[1].get_rail_end(FRONT).out_signal_location)
  create(s, { name = "rail-ramp", position = { 1, -68 }, direction = NORTH })
  line(s, 1, -76, 30, "elevated-straight-rail")
  create(s, { name = "rail-ramp", position = { 1, -144 }, direction = defines.direction.south })
  line(s, 1, -152, 30)
  local p = plan(s, area(-5, -214, 5, 5), 20)
  check(count(p.placements, function(pl) return pl.rail_layer == defines.rail_layer.elevated end) > 0,
    "nothing planned on the elevated track")
  robot_network(s, { x = 12, y = -100 })
  check(execute(p), "bot mode should return a job id")
  return { robots_built(s, p, 900) }
end

-- Cases may return a list of { delay = ticks, fn = function } steps that run
-- in order on later ticks (for anything that spans executor polling).

-- Fork/merge line with a train, a stray signal and a rail signal standing
-- where a chain signal belongs. Bots are simulated by script.
cases.bot_mode = function()
  local s = new_surface("bots")
  local rails = line(s, 1, 0, 80)
  -- A chain signal on plain track is wrong, so it is removed.
  signal_at(s, rails[1].get_rail_end(FRONT).out_signal_location, "rail-chain-signal")
  bypass(s, rails[20].get_rail_end(FRONT), 20)
  local a = area(-10, -170, 20, 5)
  local chain = nil
  for _, pl in ipairs(plan(s, a).placements) do
    if pl.kind == "chain" then chain = pl break end
  end
  check(chain, "no chain placement in the fork layout")
  local swap = signal_at(s, chain, "rail-signal")
  local loco = create(s, { name = "locomotive", position = { 1, -120 }, direction = NORTH })
  local train = loco.train
  train.manual_mode = false

  local p = plan(s, a)
  check(count(p.removals, function(r) return r == swap end) == 1, "swap signal not in removals")
  check(#p.removals >= 2, "expected the stray signal in removals too")
  check(execute(p), "bot mode should return a job id")
  check(train.manual_mode, "train not paused")
  check(swap.valid and swap.to_be_upgraded() and not swap.to_be_deconstructed(), "swap should be an upgrade")
  local ghosts = {}
  for _, pl in ipairs(p.placements) do
    if not (pl.position.x == chain.position.x and pl.position.y == chain.position.y) then
      local g = s.find_entities_filtered { name = "entity-ghost", ghost_name = signal_name(pl), position = pl.position }[1]
      check(g and g.direction == pl.direction, "missing ghost at " .. serpent.line(pl.position))
      ghosts[#ghosts + 1] = g
    end
  end
  for _, r in ipairs(p.removals) do
    check(r == swap or r.to_be_deconstructed(), "removal not marked at " .. serpent.line(r.position))
  end

  return {
    { delay = 61, fn = function()
      check(train.manual_mode, "job finished before bots worked")
      -- Bots deconstruct first; a ghost over an old signal only builds once it is gone.
      for _, r in ipairs(p.removals) do
        if r ~= swap and r.valid then r.destroy() end
      end
      check(swap.apply_upgrade(), "apply_upgrade failed")
      for _, g in ipairs(ghosts) do
        check(g.valid, "ghost vanished")
        local position, name = g.position, g.ghost_name
        local _, built = g.revive()
        check(built, "ghost could not be revived: " .. name .. " at " .. serpent.line(position))
      end
    end },
    { delay = 70, fn = function()
      check(not train.manual_mode, "train not resumed after job finished")
      for _, pl in ipairs(p.placements) do
        check(real_signal_at(s, pl), "no signal built at " .. serpent.line(pl.position))
      end
    end },
  }
end

-- Un-pausing mid-job releases the trains at once. The job forgets them, so a
-- train the player stops again afterwards stays stopped when the job ends.
-- Scripted jobs have no owner, so this waits until bot_mode's job is over.
cases.unpause_trains = function()
  local s = new_surface("unpause")
  line(s, 1, 0, 80)
  local loco = create(s, { name = "locomotive", position = { 1, -40 }, direction = NORTH })
  local train = loco.train
  train.manual_mode = false

  return {
    { delay = 100, fn = function()
      local p = plan(s, area(-5, -170, 5, 5))
      check(execute(p), "bot mode should return a job id")
      check(train.manual_mode, "train not paused")
      remote.call("auto-train-manager", "unpause_trains", nil)
      check(not train.manual_mode, "train still paused after un-pause")
      train.manual_mode = true
    end },
    { delay = 5, fn = function()
      for _, ghost in ipairs(s.find_entities_filtered { name = "entity-ghost" }) do ghost.destroy() end
    end },
    { delay = 61, fn = function()
      -- At least one executor poll has run, and the job was done: it finished.
      check(train.manual_mode, "finished job resumed a train it had let go")
    end },
  }
end

cases.instant_mode = function()
  local s = new_surface("instant")
  local rails = line(s, 1, 0, 100)
  local old = signal_at(s, rails[1].get_rail_end(FRONT).out_signal_location, "rail-chain-signal")
  local p = plan(s, area(-5, -205, 5, 5))
  check(execute(p, { instant = true }) == nil, "instant mode should not create a job")
  check(not old.valid, "old signal not removed")
  check(#p.placements >= 5, "too few placements")
  for _, pl in ipairs(p.placements) do
    check(real_signal_at(s, pl), "no real signal at " .. serpent.line(pl.position))
  end
  check(#s.find_entities_filtered { name = "entity-ghost" } == 0, "instant mode left ghosts")
end

-- Rails on a narrow causeway can have signal spots in the water beside it.
local function water_signal_plan(name, elevated)
  local s = new_surface(name)
  local rails = line(s, 1, 0, 80, elevated and "elevated-straight-rail" or nil)
  signal_at(s, rails[1].get_rail_end(FRONT).out_signal_location, "rail-chain-signal")
  if not elevated then bypass(s, rails[20].get_rail_end(FRONT), 20) end
  local a = area(-10, -170, 20, 5)
  local p = plan(s, a)
  check(#p.placements > 2, "too few shoreline placements")
  check(elevated or count(p.placements, function(pl) return pl.kind == "chain" end) > 0,
    "shoreline layout needs chain signals too")
  local tiles = {}
  for i, pl in ipairs(p.placements) do
    -- Leave one spot dry to catch unnecessary landfill on land.
    if i > 1 then
      tiles[#tiles + 1] = { name = i % 2 == 0 and "water" or "deepwater", position = pl.position }
    end
  end
  s.set_tiles(tiles, false, false)
  local wet = plan(s, a)
  check(#wet.placements == #p.placements, "water caused planned signals to be skipped")
  return s, wet, p.placements[1]
end

cases.landfill_instant_mode = function()
  for _, elevated in ipairs({ false, true }) do
    local s, p, dry = water_signal_plan("landfill-instant-" .. tostring(elevated), elevated)
    execute(p, { instant = true })
    for _, pl in ipairs(p.placements) do
      check(real_signal_at(s, pl), "missing instant signal over water")
      if pl.position.x ~= dry.position.x or pl.position.y ~= dry.position.y then
        check(s.get_tile(pl.position).name == "landfill" or elevated, "instant signal has no landfill")
        check(not elevated or s.get_tile(pl.position).collides_with("water_tile"), "elevated signal filled water")
      end
    end
    check(s.get_tile(dry.position).name == "lab-dark-1", "dry signal spot was changed")
    check(#s.find_entities_filtered { name = "tile-ghost" } == 0, "instant mode left tile ghosts")
  end
end

cases.landfill_bot_mode = function()
  local s, p, dry = water_signal_plan("landfill-bots")
  local loco = create(s, { name = "locomotive", position = { 1, -120 }, direction = NORTH })
  loco.train.manual_mode = false
  local wet
  for _, pl in ipairs(p.placements) do
    if s.get_tile(pl.position).collides_with("water_tile") then wet = pl break end
  end
  local existing = create(s, { name = "tile-ghost", inner_name = "landfill", position = wet.position })
  execute(p)
  check(existing.valid, "existing landfill ghost was replaced")
  local tiles = s.find_entities_filtered { name = "tile-ghost" }
  check(#tiles == #p.placements - 1, "missing or duplicate landfill ghosts")
  check(s.get_tile(dry.position).name == "lab-dark-1", "dry signal spot was changed")
  for _, pl in ipairs(p.placements) do
    if s.get_tile(pl.position).collides_with("water_tile") then
      check(#s.get_tile(pl.position).get_tile_ghosts(force) == 1, "signal has no landfill ghost below it")
    end
  end
  return {
    { delay = 61, fn = function()
      check(loco.train.manual_mode, "train resumed before landfill was built")
      for _, tile in ipairs(tiles) do
        tile.revive()
        check(not tile.valid, "landfill ghost could not be built")
      end
      for _, r in ipairs(p.removals) do if r.valid then r.destroy() end end
      for _, ghost in ipairs(s.find_entities_filtered { name = "entity-ghost" }) do
        local _, built = ghost.revive()
        check(built, "signal ghost could not be built on landfill")
      end
    end },
    { delay = 70, fn = function()
      check(not loco.train.manual_mode, "train did not resume after shoreline construction")
      for _, pl in ipairs(p.placements) do check(real_signal_at(s, pl), "missing shoreline signal") end
    end },
  }
end

-- Every spot of the fork layout taken by a pole. "Move" (no demolish)
-- never plans on them; "demolish" plans on a taken spot only where a joint
-- has no free one, lists the poles to remove, and robots clear them and
-- build the signals. A set of spot keys clears only those; another force's
-- buildings are never demolished.
cases.taken_spots_demolished = function()
  local s = new_surface("taken")
  local rails = line(s, 1, 0, 80)
  signal_at(s, rails[1].get_rail_end(FRONT).out_signal_location, "rail-chain-signal")
  bypass(s, rails[20].get_rail_end(FRONT), 20)
  local a = area(-10, -170, 20, 5)
  local key = function(pos) return string.format("%g,%g", pos.x, pos.y) end
  local taken = {}
  local other = game.forces["atm-other"] or game.create_force("atm-other")
  local foreign
  for i, pl in ipairs(plan(s, a).placements) do
    local pole = s.create_entity { name = "small-electric-pole", position = pl.position, force = i == 1 and other or force }
    assert(pole, "pole not placed")
    if i == 1 then foreign = pl.position end
    taken[key(pl.position)] = pole
  end

  local moved = plan(s, a)
  check(#moved.conflicts == 0 and #moved.demolitions == 0, "move mode must not demolish")
  for _, pl in ipairs(moved.placements) do check(not taken[key(pl.position)], "move mode planned on a taken spot") end

  local p = plan(s, a, nil, true)
  check(#p.conflicts > 0, "demolish mode found no taken spot to clear")
  local on_taken = count(p.placements, function(pl) return taken[key(pl.position)] ~= nil end)
  check(on_taken == #p.conflicts, "conflicts " .. #p.conflicts .. " but placements on taken spots " .. on_taken)
  for _, c in ipairs(p.conflicts) do
    check(key(c.position) ~= key(foreign), "planned to demolish another force's pole")
    check(#c.blockers == 1 and c.blockers[1] == taken[key(c.position)], "conflict blockers are not its pole")
  end
  check(#p.demolitions == #p.conflicts, "each pole should be demolished once")

  local one = plan(s, a, nil, { [p.conflicts[1].key] = true })
  check(#one.conflicts == 1 and one.conflicts[1].key == p.conflicts[1].key, "a chosen spot set must clear only those spots")

  robot_network(s, { x = 14, y = -80 })
  check(execute(p), "bot mode should return a job id")
  return { { delay = 900, fn = function()
    for _, e in ipairs(p.demolitions) do check(not e.valid, "pole on a signal spot not demolished") end
    robots_built(s, p, 0).fn()
  end } }
end

local CASE_ORDER = {
  "straight_line", "existing_signals_kept", "fork_merge", "crossing", "t_junction_crossing_curves", "siding_crossover", "station_stacker", "station_siding_in_zone",
  "two_way_skipped", "edge_signals_replaced", "edge_beside_outside_signal", "occupied_edge_spots", "occupied_signal_spots", "elevated_line", "ramp_line", "ramps_built_by_robots", "taken_spots_demolished",
  "two_way_spur", "double_track_drive_side", "train_direction",
  "bot_mode", "unpause_trains", "instant_mode", "landfill_instant_mode", "landfill_bot_mode",
}

-- Multi-tick cases: { name, steps, next_tick }.
local running = {}
local started = false
local ran_done = false

local function report(name, ok, err)
  if ok then
    print("ATM-TEST PASS " .. name)
  else
    print("ATM-TEST FAIL " .. name .. ": " .. tostring(err))
  end
end

local function schedule(name, steps, tick)
  if steps and #steps > 0 then
    running[#running + 1] = { name = name, steps = steps, next_tick = tick + steps[1].delay }
  else
    report(name, true)
  end
end

script.on_event(defines.events.on_tick, function(event)
  if not started then
    started = true
    force = game.forces.player
    for _, name in ipairs(CASE_ORDER) do
      local ok, res = pcall(cases[name])
      if ok then schedule(name, res, event.tick) else report(name, false, res) end
    end
  else
    for i = #running, 1, -1 do
      local r = running[i]
      if event.tick >= r.next_tick then
        local ok, err = pcall(table.remove(r.steps, 1).fn)
        if not ok then
          report(r.name, false, err)
          table.remove(running, i)
        elseif #r.steps == 0 then
          report(r.name, true)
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
