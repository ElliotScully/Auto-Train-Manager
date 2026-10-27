-- Builds synthetic scenes on a lab surface, plans them and every rail network
-- of the loaded save, builds the plans instantly and, a tick later, dumps each
-- scene (rails with their engine rail block, signals, stops) as JSON to
-- script-output/atm-scenes/<name>.json for tests/render_scenes.py.
local planner = require("__auto-train-manager__.scripts.planner")
local executor = require("__auto-train-manager__.scripts.executor")
local rail_graph = require("__auto-train-manager__.scripts.rail_graph")
local train_length = require("__auto-train-manager__.scripts.train_length")

local FRONT, BACK = defines.rail_direction.front, defines.rail_direction.back
local NORTH, EAST = defines.direction.north, defines.direction.east
local CONNECTIONS = { defines.rail_connection_direction.left, defines.rail_connection_direction.straight,
  defines.rail_connection_direction.right }
local DIR = "atm-scenes/"

-- Areas of the loaded save to dump (nauvis).
local SAVE_SCENES = {
  { name = "save-lake-junction", cx = -634, cy = -228, half = 32 },
  { name = "save-t-junction", cx = -205, cy = 1035, half = 32 },
  { name = "save-station-siding", cx = -527, cy = 1038, half = 42 },
  { name = "save-stacker", cx = -462, cy = -285, half = 42 },
  { name = "save-big-junction", cx = -100, cy = 125, half = 40 },
  { name = "save-copper-smelter", cx = -190, cy = -255, half = 45 },
  { name = "save-loop-crossing", cx = -560, cy = -235, half = 25 },
  { name = "save-siding-fork", cx = -535, cy = -390, half = 35 },
  { name = "save-two-way-pinch", cx = -195, cy = -370, half = 22 },
}

local force

-- Layout helpers (same as tests/atm-test).
local function create(surface, spec)
  spec.force = force
  local entity = surface.create_entity(spec)
  assert(entity, "failed to create " .. spec.name .. " at " .. serpent.line(spec.position))
  return entity
end

local function line(surface, x, y0, count)
  local rails = {}
  for k = 1, count do
    rails[k] = create(surface, { name = "straight-rail", position = { x, y0 - 2 * k + 1 }, direction = NORTH })
  end
  return rails
end

local function row(surface, y, x0, count)
  local rails = {}
  for k = 1, count do
    rails[k] = create(surface, { name = "straight-rail", position = { x0 + 2 * k - 1, y }, direction = EAST })
  end
  return rails
end

local function signal_at(surface, loc)
  return create(surface, { name = "rail-signal", position = loc.position, direction = loc.direction, rail_layer = loc.rail_layer })
end

local function end_toward(rail, dx, dy)
  local f, b = rail.get_rail_end(FRONT), rail.get_rail_end(BACK)
  local function score(e) return e.location.position.x * dx + e.location.position.y * dy end
  if score(f) >= score(b) then return f end
  return b
end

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

local function bypass(surface, fork_end, lane_rails)
  local e = extend_all(surface, fork_end, { 1, 1, -1, -1 })
  for _ = 1, lane_rails do e = extend(surface, e, 0) end
  e = extend_all(surface, e, { -1, -1, 1, 1 })
  return e.location.position
end

local function branch(surface, rail_end, turns, straights)
  local e, rail = extend_all(surface, rail_end, turns), nil
  for _ = 1, straights do e, rail = extend(surface, e, 0) end
  return rail
end

local function at(rails, y)
  for _, r in ipairs(rails) do if r.position.y == y then return r end end
end

-- Synthetic scenes: each builds around (ox, 0) on the lab surface, northbound
-- unless noted, and returns its area half-size.
local SYNTH = {}
SYNTH[#SYNTH + 1] = { name = "synth-straight", build = function(s, ox)
  local rails = line(s, ox + 1, 0, 70)
  signal_at(s, rails[1].get_rail_end(FRONT).out_signal_location)
end }
SYNTH[#SYNTH + 1] = { name = "synth-fork-merge", build = function(s, ox)
  local rails = line(s, ox + 1, 0, 70)
  signal_at(s, rails[1].get_rail_end(FRONT).out_signal_location)
  bypass(s, rails[15].get_rail_end(FRONT), 25)
end }
SYNTH[#SYNTH + 1] = { name = "synth-station-siding", build = function(s, ox)
  local rails = line(s, ox + 1, 0, 70)
  signal_at(s, rails[1].get_rail_end(FRONT).out_signal_location)
  bypass(s, rails[15].get_rail_end(FRONT), 6)
  create(s, { name = "train-stop", position = { ox + 11, -53 }, direction = NORTH })
end }
SYNTH[#SYNTH + 1] = { name = "synth-crossing", build = function(s, ox)
  local rails = line(s, ox + 1, 0, 70)
  signal_at(s, rails[1].get_rail_end(FRONT).out_signal_location)
  local ew = row(s, -71, ox - 40, 40)
  signal_at(s, end_toward(ew[1], 1, 0).out_signal_location)
end }
SYNTH[#SYNTH + 1] = { name = "synth-t-junction", build = function(s, ox)
  local south, north = line(s, ox + 1, 0, 80), line(s, ox + 7, 0, 80)
  signal_at(s, end_toward(south[80], 0, 1).out_signal_location)
  signal_at(s, north[1].get_rail_end(FRONT).out_signal_location)
  local out_south = branch(s, end_toward(at(south, -51), 0, 1), { 1, 1, 1, 1 }, 12)
  local out_north = branch(s, end_toward(at(north, -91), 0, -1), { -1, -1, -1, -1 }, 12)
  local in_south = branch(s, end_toward(at(south, -81), 0, -1), { -1, -1, -1, -1 }, 12)
  local in_north = branch(s, end_toward(at(north, -61), 0, 1), { 1, 1, 1, 1 }, 12)
  for _, r in ipairs({ out_south, out_north }) do signal_at(s, end_toward(r, -1, 0).out_signal_location) end
  for _, r in ipairs({ in_south, in_north }) do signal_at(s, end_toward(r, 1, 0).out_signal_location) end
end }

local SYNTH_SPACING = 120

local function lab_surface()
  local surface = game.create_surface("atm-scenes", { width = 1024, height = 512 })
  surface.request_to_generate_chunks({ 0, 0 }, 12)
  surface.force_generate_chunk_requests()
  local tiles = {}
  for x = -64, SYNTH_SPACING * #SYNTH do
    for y = -200, 31 do tiles[#tiles + 1] = { name = "lab-dark-1", position = { x, y } } end
  end
  surface.set_tiles(tiles)
  for _, e in ipairs(surface.find_entities({ { -64, -200 }, { SYNTH_SPACING * #SYNTH, 32 } })) do e.destroy() end
  return surface
end

local function bbox(entities)
  local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
  for _, e in ipairs(entities) do
    local p = e.position
    x0, y0 = math.min(x0, p.x), math.min(y0, p.y)
    x1, y1 = math.max(x1, p.x), math.max(y1, p.y)
  end
  return { left_top = { x = x0 - 1, y = y0 - 1 }, right_bottom = { x = x1 + 1, y = y1 + 1 } }
end

local state = { tick = 0, jobs = {} }

local function plan_and_build(surface, train_len)
  local area = bbox(surface.find_entities_filtered { type = rail_graph.RAIL_TYPES, force = force })
  local rails, stops = planner.collect(surface, force, area)
  local plan = planner.plan(surface, force, area,
    { train_length = train_len or train_length.detect(surface, force, rails, stops) })
  local before = {}
  for _, e in ipairs(surface.find_entities_filtered { type = rail_graph.SIGNAL_TYPES, force = force }) do
    before[e.unit_number] = true
  end
  executor.execute(nil, plan, { instant = true })
  local role_at = {}
  for _, list in ipairs({ plan.placements, plan.kept_placements }) do
    for _, pl in ipairs(list) do
      role_at[string.format("%g,%g", pl.position.x, pl.position.y)] = pl.role
    end
  end
  return { before = before, role_at = role_at, train_length = plan.train_length, warnings = plan.warnings }
end

local function loc_json(loc)
  return string.format('{"x":%.3f,"y":%.3f,"d":%d,"l":%d}', loc.position.x, loc.position.y, loc.direction, loc.rail_layer)
end

-- Rail blocks as the engine sees them: union of rails that share a block,
-- checked between connected rails and between rails close enough to cross.
local function block_ids(surface, rails)
  local index, parent = {}, {}
  for i, r in ipairs(rails) do index[r.unit_number] = i; parent[i] = i end
  local function find(i)
    while parent[i] ~= i do parent[i] = parent[parent[i]]; i = parent[i] end
    return i
  end
  for i, r in ipairs(rails) do
    for _, re in ipairs({ FRONT, BACK }) do
      local rail_end = r.get_rail_end(re)
      for _, c in ipairs(CONNECTIONS) do
        local cursor = rail_end.make_copy()
        if cursor.move_forward(c) then
          local j = index[cursor.rail.unit_number]
          if j and r.is_rail_in_same_rail_block_as(cursor.rail) then parent[find(i)] = find(j) end
        end
      end
    end
    for _, other in ipairs(surface.find_entities_filtered { position = r.position, radius = 6, type = rail_graph.RAIL_TYPES }) do
      local j = index[other.unit_number]
      if j and find(i) ~= find(j) and r.is_rail_in_same_rail_block_as(other) then parent[find(i)] = find(j) end
    end
  end
  local ids = {}
  for i = 1, #rails do ids[i] = find(i) end
  return ids
end

local function dump(name, surface, area, built)
  local rails = surface.find_entities_filtered { area = area, type = rail_graph.RAIL_TYPES, force = force }
  local blocks = block_ids(surface, rails)
  local block_of = {}
  for i, r in ipairs(rails) do block_of[r.unit_number] = blocks[i] end
  local parts = {}
  for i, r in ipairs(rails) do
    parts[#parts + 1] = string.format('{"t":"%s","b":%d,"a":%s,"z":%s}', r.type, blocks[i],
      loc_json(r.get_rail_end(FRONT).location), loc_json(r.get_rail_end(BACK).location))
  end
  local signals = {}
  for _, e in ipairs(surface.find_entities_filtered { area = area, type = rail_graph.SIGNAL_TYPES, force = force }) do
    local role = built.role_at[string.format("%g,%g", e.position.x, e.position.y)]
    local status = built.before[e.unit_number] and (role and "kept" or "edge") or "new"
    -- A signal whose rails on both sides are in one block splits nothing.
    -- Its joint is the rail end whose signal locations include it; every
    -- rail with an end at that joint is on one side or the other.
    local connected = e.get_connected_rails()
    local seen_blocks, n_blocks, joint = {}, 0, nil
    for _, r in ipairs(surface.find_entities_filtered { position = e.position, radius = 10, type = rail_graph.RAIL_TYPES }) do
      for _, re in ipairs({ FRONT, BACK }) do
        local rail_end = r.get_rail_end(re)
        for _, field in ipairs({ "out_signal_location", "in_signal_location",
            "alternative_out_signal_location", "alternative_in_signal_location" }) do
          local loc = rail_end[field]
          if loc and math.abs(loc.position.x - e.position.x) < 0.01 and math.abs(loc.position.y - e.position.y) < 0.01
            and loc.direction == e.direction then
            joint = rail_end.location
          end
        end
      end
    end
    -- Block ahead: rails at the joint that trains enter when passing the
    -- signal (their end there points back against travel).
    local ahead = 0
    if joint then
      local angle = e.direction * math.pi / 8
      local tx, ty = -math.sin(angle), math.cos(angle)
      for _, r in ipairs(surface.find_entities_filtered { position = joint.position, radius = 10, type = rail_graph.RAIL_TYPES }) do
        for _, re in ipairs({ FRONT, BACK }) do
          local loc = r.get_rail_end(re).location
          local p = loc.position
          if math.abs(p.x - joint.position.x) < 0.01 and math.abs(p.y - joint.position.y) < 0.01
            and loc.rail_layer == joint.rail_layer then
            local b = block_of[r.unit_number] or -r.unit_number
            if not seen_blocks[b] then seen_blocks[b] = true; n_blocks = n_blocks + 1 end
            local da = loc.direction * math.pi / 8
            if math.sin(da) * tx - math.cos(da) * ty < 0 then ahead = b end
          end
        end
      end
    end
    signals[#signals + 1] = string.format('{"k":"%s","x":%.3f,"y":%.3f,"d":%d,"l":%d,"r":"%s","s":"%s","c":%d,"u":%s,"ab":%d}',
      e.type == "rail-chain-signal" and "chain" or "rail", e.position.x, e.position.y, e.direction, e.rail_layer,
      role or "", status, #connected, (joint and n_blocks < 2) and "true" or "false", ahead)
  end
  local stops = {}
  for _, e in ipairs(surface.find_entities_filtered { area = area, type = "train-stop", force = force }) do
    stops[#stops + 1] = string.format('{"x":%.3f,"y":%.3f,"d":%d,"n":%q}', e.position.x, e.position.y, e.direction, e.backer_name)
  end
  helpers.write_file(DIR .. name .. ".json", string.format(
    '{"name":%q,"area":[%g,%g,%g,%g],"train_length":%g,"rails":[%s],"signals":[%s],"stops":[%s]}',
    name, area.left_top.x, area.left_top.y, area.right_bottom.x, area.right_bottom.y, built.train_length,
    table.concat(parts, ","), table.concat(signals, ","), table.concat(stops, ",")))
end

script.on_event(defines.events.on_tick, function()
  state.tick = state.tick + 1
  if state.tick == 1 then
    force = game.forces.player
    local lab = lab_surface()
    for k, scene in ipairs(SYNTH) do
      local ox = (k - 1) * SYNTH_SPACING
      scene.build(lab, ox)
      scene.area = { left_top = { x = ox - 45, y = -190 }, right_bottom = { x = ox + 45, y = 10 } }
    end
    state.lab = plan_and_build(lab, 30)
    if game.surfaces.nauvis then
      local any = game.surfaces.nauvis.find_entities_filtered { type = rail_graph.RAIL_TYPES, force = force, limit = 1 }
      if #any > 0 then state.save = plan_and_build(game.surfaces.nauvis) end
    end
    -- Blueprint surfaces from tests/bp_check.sh: each is planned and dumped whole.
    state.bp = {}
    for _, surface in pairs(game.surfaces) do
      if surface.name:match("^bp%d+$") then
        local rails = surface.find_entities_filtered { type = rail_graph.RAIL_TYPES, force = force }
        if #rails > 0 then
          state.bp[#state.bp + 1] = { surface = surface, area = bbox(rails), built = plan_and_build(surface) }
        end
      end
    end
  elseif state.tick == 3 then
    for _, scene in ipairs(SYNTH) do dump(scene.name, game.surfaces["atm-scenes"], scene.area, state.lab) end
    if state.save then
      for _, scene in ipairs(SAVE_SCENES) do
        dump(scene.name, game.surfaces.nauvis, {
          left_top = { x = scene.cx - scene.half, y = scene.cy - scene.half },
          right_bottom = { x = scene.cx + scene.half, y = scene.cy + scene.half } }, state.save)
      end
    end
    for _, bp in ipairs(state.bp) do dump(bp.surface.name, bp.surface, bp.area, bp.built) end
    helpers.write_file(DIR .. "done.txt", "done\n")
    print("ATM-SCENES DONE")
  end
end)
