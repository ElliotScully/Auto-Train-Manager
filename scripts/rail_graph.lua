-- Rail collection, connectivity graph and signal lookup.
--
-- Rails are addressed by their index in the sorted `rails` array. A travel
-- state is (rail index, end): "a train on this rail moving toward this end".
--
-- Verified in the headless harness (2.1.23):
--  * LuaRailEnd:move_forward lands on the neighbour rail with `direction`
--    set to the neighbour's far end, so the connecting end is the opposite one.
--  * out_signal_location of end E is on the right of travel toward E and
--    guards trains leaving the rail through E; in_signal_location guards
--    trains entering the rail through E.
--  * Ghost signals do not expose rail_layer.
local waterways = require("scripts.waterways")

local M = {}

M.RAIL_TYPES = {
  "straight-rail", "half-diagonal-rail", "curved-rail-a", "curved-rail-b",
  "legacy-straight-rail", "legacy-curved-rail",
  "elevated-straight-rail", "elevated-half-diagonal-rail",
  "elevated-curved-rail-a", "elevated-curved-rail-b", "rail-ramp",
}
M.SIGNAL_TYPES = { "rail-signal", "rail-chain-signal" }

-- Signal locations construction robots (and players) are refused at, though
-- script placement accepts them, so a signal planned there stays a ghost
-- forever. Measured with robots on a ghost at every location of every rail
-- type in all 16 directions, ground and elevated (2.1.23):
--  * the alternative locations of half diagonals and curved-a rails;
--  * every location of a rail ramp, at both ends: the neighbouring rail's
--    locations at the same joint are fine.
-- All other locations are fine. Cargo Ships' waterways share the rail
-- types and measure the same with buoys on water (2.1.24).
local NO_ALTERNATIVE_SPOTS = {
  ["half-diagonal-rail"] = true, ["curved-rail-a"] = true,
  ["elevated-half-diagonal-rail"] = true, ["elevated-curved-rail-a"] = true,
}
local NO_SPOTS = { ["rail-ramp"] = true }

-- Whether signals may be planned on the rail's alternative locations.
function M.alternative_spots_usable(rail)
  return not (NO_ALTERNATIVE_SPOTS[rail.type] or NO_SPOTS[rail.type])
end

-- Whether signals may be planned on any of the rail's own locations.
-- Never on a Cargo Ships bridge: Cargo Ships signals it itself.
function M.spots_usable(rail)
  return not (NO_SPOTS[rail.type] or waterways.is_bridge_rail(rail))
end

local FRONT = defines.rail_direction.front
local BACK = defines.rail_direction.back
M.ENDS = { FRONT, BACK }

local CONNECTIONS = {
  defines.rail_connection_direction.left,
  defines.rail_connection_direction.straight,
  defines.rail_connection_direction.right,
}

function M.other_end(rail_end)
  if rail_end == FRONT then return BACK end
  return FRONT
end

-- Accepts both {left_top=..., right_bottom=...} and {{x,y},{x,y}} forms.
function M.normalize_area(area)
  local lt = area.left_top or area[1]
  local rb = area.right_bottom or area[2]
  local function xy(p) return { x = p.x or p[1], y = p.y or p[2] } end
  return { left_top = xy(lt), right_bottom = xy(rb) }
end

local function inside(area, pos)
  return pos.x >= area.left_top.x and pos.x <= area.right_bottom.x
    and pos.y >= area.left_top.y and pos.y <= area.right_bottom.y
end

-- Rails of `force` whose centre lies inside `area` and has x0 <= x < x1
-- (a vertical strip, so collecting can be spread over ticks). Cargo Ships
-- bridges are left out: to the plan they are track outside the selection.
function M.collect_strip(surface, force, area, x0, x1)
  local strip = {
    left_top = { x = math.max(area.left_top.x, x0 - 4), y = area.left_top.y },
    right_bottom = { x = math.min(area.right_bottom.x, x1 + 4), y = area.right_bottom.y },
  }
  local rails = {}
  for _, rail in ipairs(surface.find_entities_filtered{ area = strip, type = M.RAIL_TYPES, force = force }) do
    local p = rail.position
    if p.x >= x0 and p.x < x1 and inside(area, p) and not rail.name:find("^dummy%-")
        and not waterways.is_bridge_rail(rail) then
      rails[#rails + 1] = rail
    end
  end
  return rails
end

-- Sorts entities by position (then name, direction), reading each entity
-- once: comparator calls into the engine are slow.
local function sort_entities(entities)
  local keyed = {}
  for i, e in ipairs(entities) do
    local p = e.position
    keyed[i] = { x = p.x, y = p.y, name = e.name, direction = e.direction, entity = e }
  end
  table.sort(keyed, function(a, b)
    if a.x ~= b.x then return a.x < b.x end
    if a.y ~= b.y then return a.y < b.y end
    if a.name ~= b.name then return a.name < b.name end
    return a.direction < b.direction
  end)
  for i, k in ipairs(keyed) do entities[i] = k.entity end
end

-- Sorts collected rails and finds the train stops connected to them.
function M.finish_collect(surface, force, area, rails)
  sort_entities(rails)
  local unit_set = {}
  for _, rail in ipairs(rails) do unit_set[rail.unit_number] = true end
  local stops = {}
  for _, stop in ipairs(surface.find_entities_filtered{ area = area, type = "train-stop", force = force }) do
    local rail = stop.connected_rail
    if rail and unit_set[rail.unit_number] then stops[#stops + 1] = stop end
  end
  sort_entities(stops)
  return rails, stops
end

-- Rails (sorted by position) of `force` whose centre lies inside `area`,
-- and the train stops connected to one of them.
function M.collect(surface, force, area)
  area = M.normalize_area(area)
  local rails = M.collect_strip(surface, force, area, area.left_top.x, area.right_bottom.x + 1)
  return M.finish_collect(surface, force, area, rails)
end

local function end_info(rail, rail_end, index_of)
  local re = rail.get_rail_end(rail_end)
  local info = {
    location = re.location,
    out_loc = re.out_signal_location,
    in_loc = re.in_signal_location,
    alt_out_loc = re.alternative_out_signal_location,
    alt_in_loc = re.alternative_in_signal_location,
    usable = M.spots_usable(rail),
    alt_usable = M.alternative_spots_usable(rail),
    waterway = waterways.is_waterway(rail), -- buoys, not rail signals
    neighbours = {},
  }
  for _, connection in ipairs(CONNECTIONS) do
    local cursor = re.make_copy()
    if cursor.move_forward(connection) then
      local other = cursor.rail
      info.neighbours[#info.neighbours + 1] = {
        rail = other,
        index = index_of[other.unit_number], -- nil when outside the selection
        rail_end = M.other_end(cursor.direction),
      }
    end
  end
  return info
end

-- graph.ends[i][end] = { index = i, location, out_loc, in_loc, alt_out_loc, alt_in_loc, usable, alt_usable, waterway,
--                        neighbours = { {rail, index|nil, rail_end}, ... } }
-- Built in two parts so a plan can spread the work over ticks:
-- M.new_graph, then M.build_ends(graph, i) for every rail.
function M.new_graph(rails)
  local index_of = {}
  for i, rail in ipairs(rails) do index_of[rail.unit_number] = i end
  return { rails = rails, index_of = index_of, ends = {} }
end

function M.build_ends(graph, i)
  local rail = graph.rails[i]
  graph.ends[i] = { [FRONT] = end_info(rail, FRONT, graph.index_of), [BACK] = end_info(rail, BACK, graph.index_of) }
  graph.ends[i][FRONT].index, graph.ends[i][BACK].index = i, i
end

function M.build(rails)
  local graph = M.new_graph(rails)
  for i = 1, #rails do M.build_ends(graph, i) end
  return graph
end

-- All signal locations of an end, in fixed order.
function M.signal_locations(info)
  local locs = { info.out_loc, info.in_loc }
  if info.alt_out_loc then locs[#locs + 1] = info.alt_out_loc end
  if info.alt_in_loc then locs[#locs + 1] = info.alt_in_loc end
  return locs
end

local function xyd_key(position, direction)
  return string.format("%.2f,%.2f,%d", position.x, position.y, direction)
end

function M.location_key(loc)
  return xyd_key(loc.position, loc.direction) .. "," .. loc.rail_layer
end

-- Where a signal at `loc` sits, out of `rails`: one slot per rail end that
-- has `loc` as a signal location, as { rail = unit number, joint = key of
-- the end's location, across = unit numbers of the rails past that joint,
-- main = true unless it is an alternative location }.
function M.signal_slots(rails, loc)
  local key, slots = M.location_key(loc), {}
  for _, rail in ipairs(rails) do
    for _, rail_end in ipairs(M.ENDS) do
      local re = rail.get_rail_end(rail_end)
      for k, l in ipairs({ re.out_signal_location, re.in_signal_location,
          re.alternative_out_signal_location or false, re.alternative_in_signal_location or false }) do
        if l and M.location_key(l) == key then
          local across = {}
          for _, nb in ipairs(end_info(rail, rail_end, {}).neighbours) do across[#across + 1] = nb.rail.unit_number end
          slots[#slots + 1] = { rail = rail.unit_number, across = across, main = k <= 2, joint = M.location_key({
            position = re.location.position, direction = 0, rail_layer = re.location.rail_layer }) }
          break
        end
      end
    end
  end
  return slots
end

-- Signal slots taken, per direction. Measured on a real save, placing a
-- second signal facing the same way: at a joint the engine attaches one
-- per rail end and none on the far side of the joint from one it has there
-- (forks and merges too), and one per rail on its main (not alternative)
-- locations; every such second signal stayed detached. A main and an
-- alternative location at the two ends of one rail both attach.
function M.new_slot_set()
  return {}
end

function M.hold_slots(set, slots, direction)
  for _, s in ipairs(slots) do
    set[s.rail .. "@" .. s.joint .. "/" .. direction] = true
    for _, unit in ipairs(s.across) do set[unit .. "@" .. s.joint .. "/" .. direction] = true end
    if s.main then set[s.rail .. "/" .. direction] = true end
  end
end

function M.slots_taken(set, slots, direction)
  for _, s in ipairs(slots) do
    if set[s.rail .. "@" .. s.joint .. "/" .. direction] or (s.main and set[s.rail .. "/" .. direction]) then
      return true
    end
  end
  return false
end

-- Index of existing signals and signal ghosts around `area`: plain data
-- (it is kept in storage while a plan is computed over several ticks).
-- Look up with M.signals_at(index, location).
function M.index_signals(surface, force, area)
  area = M.normalize_area(area)
  local search = {
    left_top = { x = area.left_top.x - 4, y = area.left_top.y - 4 },
    right_bottom = { x = area.right_bottom.x + 4, y = area.right_bottom.y + 4 },
  }
  local by_key = {}
  local function add(s)
    s.kind = (s.type == "rail-chain-signal") and "chain" or "rail"
    local key = xyd_key(s.entity.position, s.entity.direction)
    local list = by_key[key]
    if not list then list = {}; by_key[key] = list end
    list[#list + 1] = s
  end
  for _, e in ipairs(surface.find_entities_filtered{ area = search, type = M.SIGNAL_TYPES, force = force }) do
    -- detached: built where no rail takes it (it guards nothing). wrong: a
    -- rail signal on a waterway, or a buoy on a rail. bridge: a signal of a
    -- Cargo Ships bridge (both ways at every entrance; never removed).
    local rails = e.get_connected_rails()
    add({ entity = e, type = e.type, ghost = false, layer = e.rail_layer, detached = #rails == 0,
      wrong = not waterways.signal_fits(e, rails), bridge = waterways.is_bridge_signal(e) })
  end
  for _, e in ipairs(surface.find_entities_filtered{ area = search, type = "entity-ghost", ghost_type = M.SIGNAL_TYPES, force = force }) do
    add({ entity = e, type = e.ghost_type, ghost = true })
  end
  return { by_key = by_key }
end

-- Signals of the index at a location: array of { entity, kind, ghost, detached, wrong, bridge }.
function M.signals_at(index, loc)
  local result = {}
  for _, s in ipairs(index.by_key[xyd_key(loc.position, loc.direction)] or {}) do
    -- Ghosts have no readable layer; accept them on either layer.
    if (s.ghost or s.layer == loc.rail_layer) and s.entity.valid then result[#result + 1] = s end
  end
  return result
end

return M
