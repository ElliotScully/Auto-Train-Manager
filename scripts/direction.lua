-- Travel direction inference for selected rails.
--
-- Rails are grouped into segments: maximal unbranched chains between joints
-- where more than one rail meets (or dead ends / the selection boundary).
-- Each segment has a "forward" orientation; its direction is a bit set:
-- FWD (travel along forward), REV (against it), BOTH (two-way).
--
-- 1. Direct evidence per segment: signals, train stops, automatic trains.
--    Conflicting direct evidence makes the segment two-way.
-- 2. Propagate from one-way segments through joints, one hop per wave.
--    Segments already decided are never changed; a segment offered both
--    directions in the same wave becomes two-way and stops there. Two-way
--    segments never propagate.
-- 3. Segments still undecided take drive-side evidence (double track: the
--    track with its partner on the far side of the drive side), then
--    propagate again into undecided segments only.
-- Everything iterates arrays in sorted order, so the result is deterministic.
local rail_graph = require("scripts.rail_graph")

local M = {}

local FRONT = defines.rail_direction.front
local BACK = defines.rail_direction.back
local other_end = rail_graph.other_end

local FWD, REV, BOTH = 1, 2, 3

-- Parallel tracks closer than this (perpendicular, tiles) count as double track.
-- Straight pairs are 4/6/8 apart; diagonals land on multiples of 1.41 (2.83,
-- 4.24, ...) and half-diagonals on multiples of 0.89 (3.58, 5.37, ...).
local PARTNER_MIN, PARTNER_MAX = 2.5, 10
local STRAIGHT_TYPES = {
  "straight-rail", "half-diagonal-rail", "legacy-straight-rail",
  "elevated-straight-rail", "elevated-half-diagonal-rail",
}

local function merge(a, b)
  if not a then return b end
  if not b or a == b then return a end
  return BOTH
end

-- A joint is simple when exactly one selected rail sits on each side of it.
local function simple_neighbour(graph, i, rail_end)
  local nbs = graph.ends[i][rail_end].neighbours
  if #nbs ~= 1 or not nbs[1].index then return nil end
  local nb = nbs[1]
  if #graph.ends[nb.index][nb.rail_end].neighbours ~= 1 then return nil end
  return nb
end

-- seg_of[i] = segment index; forward[i] = rail end of i that points along
-- the segment's forward orientation; segments[s] = { first, last } rails.
local function build_segments(graph)
  local seg_of, forward, segments = {}, {}, {}
  for i = 1, #graph.rails do
    if not seg_of[i] then
      local s = #segments + 1
      seg_of[i], forward[i] = s, FRONT
      -- Walk forward, then backward, through simple joints.
      local last, cur, e = i, i, FRONT
      while true do
        local nb = simple_neighbour(graph, cur, e)
        if not nb or seg_of[nb.index] then break end
        cur, e = nb.index, other_end(nb.rail_end)
        seg_of[cur], forward[cur] = s, e
        last = cur
      end
      local first = i
      cur, e = i, BACK
      while true do
        local nb = simple_neighbour(graph, cur, e)
        if not nb or seg_of[nb.index] then break end
        cur, e = nb.index, other_end(nb.rail_end)
        seg_of[cur], forward[cur] = s, nb.rail_end
        first = cur
      end
      segments[s] = { first = first, last = last }
    end
  end
  return seg_of, forward, segments
end

-- Bit for "a train on rail i travels toward rail_end".
local function bit_of(forward, i, rail_end)
  return (forward[i] == rail_end) and FWD or REV
end

local function heading(train)
  if train.path then return train.path.is_front end
  if train.speed > 0 then return true end
  if train.speed < 0 then return false end
  local movers = train.locomotives
  if #movers.front_movers > 0 and #movers.back_movers == 0 then return true end
  if #movers.back_movers > 0 and #movers.front_movers == 0 then return false end
  return nil
end

local function direct_evidence(graph, seg_of, forward, signals, stops, trains)
  local direct = {}
  local function add(i, rail_end)
    if not i then return end
    local s = seg_of[i]
    direct[s] = merge(direct[s], bit_of(forward, i, rail_end))
  end
  -- A Cargo Ships bridge guards both directions at each entrance: no evidence.
  local function signalled(loc)
    for _, s in ipairs(rail_graph.signals_at(signals, loc)) do
      if not s.bridge then return true end
    end
    return false
  end
  for i = 1, #graph.rails do
    for _, rail_end in ipairs(rail_graph.ENDS) do
      local info = graph.ends[i][rail_end]
      if signalled(info.out_loc) then add(i, rail_end) end
      if signalled(info.in_loc) then add(i, other_end(rail_end)) end
      if info.alt_out_loc and signalled(info.alt_out_loc) then add(i, rail_end) end
      if info.alt_in_loc and signalled(info.alt_in_loc) then add(i, other_end(rail_end)) end
    end
  end
  for _, stop in ipairs(stops) do
    add(graph.index_of[stop.connected_rail.unit_number], stop.connected_rail_direction)
  end
  for _, train in ipairs(trains) do
    local ahead = heading(train)
    if ahead ~= nil then
      local f, b = train.front_end, train.back_end
      if ahead then
        add(graph.index_of[f.rail.unit_number], f.direction)
        add(graph.index_of[b.rail.unit_number], other_end(b.direction))
      else
        add(graph.index_of[b.rail.unit_number], b.direction)
        add(graph.index_of[f.rail.unit_number], other_end(f.direction))
      end
    end
  end
  return direct
end

-- Chord of a rail from its back end to its front end (cached per rail).
local function chord(rail, cache)
  local cached = cache[rail.unit_number]
  if cached then return cached end
  local b = rail.get_rail_end(BACK).location
  local f = rail.get_rail_end(FRONT).location
  local ux, uy = f.position.x - b.position.x, f.position.y - b.position.y
  local len = math.sqrt(ux * ux + uy * uy)
  cached = {
    mx = (f.position.x + b.position.x) / 2, my = (f.position.y + b.position.y) / 2,
    ux = ux / len, uy = uy / len, len = len, layer = f.rail_layer,
  }
  cache[rail.unit_number] = cached
  return cached
end

-- Rail end trains on `rail` should travel toward on a double track, or nil.
local function drive_side_end(surface, rail, drive_side, cache)
  local c = chord(rail, cache)
  local left, right = false, false
  local nearby = surface.find_entities_filtered{
    position = { c.mx, c.my }, radius = PARTNER_MAX + 2, type = STRAIGHT_TYPES, force = rail.force,
  }
  for _, other in ipairs(nearby) do
    if other ~= rail and not other.name:find("^dummy%-") then
      local o = chord(other, cache)
      local parallel = math.abs(c.ux * o.uy - c.uy * o.ux) < 0.01
      local dx, dy = o.mx - c.mx, o.my - c.my
      local along = dx * c.ux + dy * c.uy
      local side = dx * -c.uy + dy * c.ux -- positive = right of travel toward front
      if parallel and o.layer == c.layer and math.abs(along) < (c.len + o.len) / 2
        and math.abs(side) >= PARTNER_MIN and math.abs(side) <= PARTNER_MAX then
        if side > 0 then right = true else left = true end
      end
    end
  end
  if left == right then return nil end
  -- Right-hand traffic: the opposite track is on the left of travel.
  local toward_front = left
  if drive_side == "left" then toward_front = right end
  return toward_front and FRONT or BACK
end

-- Segment directions guessed from double track, by rail-length majority.
local function drive_side_evidence(graph, seg_of, forward, undecided, surface, drive_side)
  local weight, cache = {}, {}
  for i, rail in ipairs(graph.rails) do
    local s = seg_of[i]
    if undecided(s) then
      local rail_end = drive_side_end(surface, rail, drive_side, cache)
      if rail_end then
        local w = weight[s] or { [FWD] = 0, [REV] = 0 }
        local bit = bit_of(forward, i, rail_end)
        w[bit] = w[bit] + rail.rail_length
        weight[s] = w
      end
    end
  end
  local guess = {}
  for s, w in pairs(weight) do
    if w[FWD] > w[REV] then guess[s] = FWD elseif w[REV] > w[FWD] then guess[s] = REV end
  end
  return guess
end

-- Segments next to segment s when it has direction `dir`, with the direction
-- they get: rails after the exit joint leave it, rails before the entry feed it.
local function implied(graph, seg_of, forward, segment, dir, out)
  local exit_rail, entry_rail = segment.last, segment.first
  local exit_end, entry_end = forward[segment.last], other_end(forward[segment.first])
  if dir == REV then
    exit_rail, entry_rail = segment.first, segment.last
    exit_end, entry_end = other_end(forward[segment.first]), forward[segment.last]
  end
  for _, nb in ipairs(graph.ends[exit_rail][exit_end].neighbours) do
    if nb.index then out[#out + 1] = { seg_of[nb.index], bit_of(forward, nb.index, other_end(nb.rail_end)) } end
  end
  for _, nb in ipairs(graph.ends[entry_rail][entry_end].neighbours) do
    if nb.index then out[#out + 1] = { seg_of[nb.index], bit_of(forward, nb.index, nb.rail_end) } end
  end
end

-- Breadth-first waves from `frontier`; only fills segments with dir[s] == nil.
local function propagate(graph, seg_of, forward, segments, dir, frontier)
  while #frontier > 0 do
    local offers, order = {}, {}
    for _, s in ipairs(frontier) do
      local out = {}
      implied(graph, seg_of, forward, segments[s], dir[s], out)
      for _, o in ipairs(out) do
        local t, bit = o[1], o[2]
        if dir[t] == nil then
          if offers[t] == nil then order[#order + 1] = t end
          offers[t] = merge(offers[t], bit)
        end
      end
    end
    frontier = {}
    for _, t in ipairs(order) do
      dir[t] = offers[t]
      if dir[t] ~= BOTH then frontier[#frontier + 1] = t end
    end
  end
end

local function one_way_segments(dir, count)
  local list = {}
  for s = 1, count do
    if dir[s] == FWD or dir[s] == REV then list[#list + 1] = s end
  end
  return list
end

local function sorted_trains(surface, force)
  local trains = game.train_manager.get_trains{ surface = surface, force = force, is_manual = false }
  table.sort(trains, function(a, b) return a.id < b.id end)
  return trains
end

-- ctx = { surface, force, drive_side = "right"|"left" }
-- Returns:
--   toward[i] = rail end trains travel toward (only for one-way rails)
--   status[i] = "one_way" | "two_way" | "unknown"
function M.resolve(graph, signals, stops, ctx)
  local seg_of, forward, segments = build_segments(graph)
  local trains = sorted_trains(ctx.surface, ctx.force)
  local dir = direct_evidence(graph, seg_of, forward, signals, stops, trains)
  propagate(graph, seg_of, forward, segments, dir, one_way_segments(dir, #segments))

  local guess = drive_side_evidence(graph, seg_of, forward,
    function(s) return dir[s] == nil end, ctx.surface, ctx.drive_side or "right")
  local seeds = {}
  for s = 1, #segments do
    if guess[s] then
      dir[s] = guess[s]
      seeds[#seeds + 1] = s
    end
  end
  propagate(graph, seg_of, forward, segments, dir, seeds)

  local toward, status = {}, {}
  for i = 1, #graph.rails do
    local d = dir[seg_of[i]]
    if d == BOTH then
      status[i] = "two_way"
    elseif d == nil then
      status[i] = "unknown"
    else
      status[i] = "one_way"
      toward[i] = (d == FWD) and forward[i] or other_end(forward[i])
    end
  end
  return toward, status
end

return M
