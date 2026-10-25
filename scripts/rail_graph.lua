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
local M = {}

M.RAIL_TYPES = {
  "straight-rail", "half-diagonal-rail", "curved-rail-a", "curved-rail-b",
  "legacy-straight-rail", "legacy-curved-rail",
  "elevated-straight-rail", "elevated-half-diagonal-rail",
  "elevated-curved-rail-a", "elevated-curved-rail-b", "rail-ramp",
}
M.SIGNAL_TYPES = { "rail-signal", "rail-chain-signal" }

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

local function by_position(a, b)
  local pa, pb = a.position, b.position
  if pa.x ~= pb.x then return pa.x < pb.x end
  if pa.y ~= pb.y then return pa.y < pb.y end
  if a.name ~= b.name then return a.name < b.name end
  return a.direction < b.direction
end

-- Rails (sorted by position) of `force` whose centre lies inside `area`,
-- and the train stops connected to one of them.
function M.collect(surface, force, area)
  area = M.normalize_area(area)
  local rails = {}
  local unit_set = {}
  for _, rail in ipairs(surface.find_entities_filtered{ area = area, type = M.RAIL_TYPES, force = force }) do
    if inside(area, rail.position) and not rail.name:find("^dummy%-") then
      rails[#rails + 1] = rail
      unit_set[rail.unit_number] = true
    end
  end
  table.sort(rails, by_position)

  local stops = {}
  for _, stop in ipairs(surface.find_entities_filtered{ area = area, type = "train-stop", force = force }) do
    local rail = stop.connected_rail
    if rail and unit_set[rail.unit_number] then stops[#stops + 1] = stop end
  end
  table.sort(stops, by_position)
  return rails, stops
end

local function end_info(rail, rail_end, index_of)
  local re = rail.get_rail_end(rail_end)
  local info = {
    location = re.location,
    out_loc = re.out_signal_location,
    in_loc = re.in_signal_location,
    alt_out_loc = re.alternative_out_signal_location,
    alt_in_loc = re.alternative_in_signal_location,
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

-- graph.ends[i][end] = { location, out_loc, in_loc, alt_out_loc, alt_in_loc,
--                        neighbours = { {rail, index|nil, rail_end}, ... } }
function M.build(rails)
  local index_of = {}
  for i, rail in ipairs(rails) do index_of[rail.unit_number] = i end
  local ends = {}
  for i, rail in ipairs(rails) do
    ends[i] = { [FRONT] = end_info(rail, FRONT, index_of), [BACK] = end_info(rail, BACK, index_of) }
  end
  return { rails = rails, index_of = index_of, ends = ends }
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

-- Index of existing signals and signal ghosts around `area`.
-- Returns an object with :at(location) -> array of { entity, kind, ghost }.
function M.index_signals(surface, force, area)
  area = M.normalize_area(area)
  local search = {
    left_top = { x = area.left_top.x - 4, y = area.left_top.y - 4 },
    right_bottom = { x = area.right_bottom.x + 4, y = area.right_bottom.y + 4 },
  }
  local found = {}
  for _, e in ipairs(surface.find_entities_filtered{ area = search, type = M.SIGNAL_TYPES, force = force }) do
    found[#found + 1] = { entity = e, type = e.type, ghost = false, layer = e.rail_layer }
  end
  for _, e in ipairs(surface.find_entities_filtered{ area = search, type = "entity-ghost", ghost_type = M.SIGNAL_TYPES, force = force }) do
    found[#found + 1] = { entity = e, type = e.ghost_type, ghost = true }
  end

  local by_key = {}
  for _, s in ipairs(found) do
    s.kind = (s.type == "rail-chain-signal") and "chain" or "rail"
    local key = xyd_key(s.entity.position, s.entity.direction)
    local list = by_key[key]
    if not list then list = {}; by_key[key] = list end
    list[#list + 1] = s
  end

  local index = {}
  function index.at(loc)
    local result = {}
    for _, s in ipairs(by_key[xyd_key(loc.position, loc.direction)] or {}) do
      -- Ghosts have no readable layer; accept them on either layer.
      if s.ghost or s.layer == loc.rail_layer then result[#result + 1] = s end
    end
    return result
  end
  return index
end

return M
