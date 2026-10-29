-- Plans every rail network of a loaded save and prints a summary.
-- Lines are prefixed "ATM-CHECK" for tests/save_check.sh.
local planner = require("__auto-train-manager__.scripts.planner")
local rail_graph = require("__auto-train-manager__.scripts.rail_graph")
local train_length = require("__auto-train-manager__.scripts.train_length")
local direction = require("__auto-train-manager__.scripts.direction")
local executor = require("__auto-train-manager__.scripts.executor")
local clusters = require("__auto-train-manager__.scripts.clusters")

local SAMPLES = 6

local function out(...)
  local parts = { ... }
  for i = 1, #parts do parts[i] = tostring(parts[i]) end
  print("ATM-CHECK " .. table.concat(parts, " "))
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

local function fmt(p) return string.format("(%.1f,%.1f)", p.x, p.y) end

-- A few placements spread over the list, with the rails and signals near them.
local function spot_check(surface, force, placements)
  local step = math.max(1, math.floor(#placements / SAMPLES))
  for k = 1, #placements, step do
    local pl = placements[k]
    local near = {}
    for _, r in ipairs(surface.find_entities_filtered{ position = pl.position, radius = 2.5, type = rail_graph.RAIL_TYPES, force = force }) do
      near[#near + 1] = r.name .. fmt(r.position) .. "d" .. r.direction
    end
    local signals = {}
    for _, sg in ipairs(surface.find_entities_filtered{ position = pl.position, radius = 6, type = rail_graph.SIGNAL_TYPES, force = force }) do
      signals[#signals + 1] = sg.type .. fmt(sg.position) .. "d" .. sg.direction
    end
    out("sample", pl.kind, fmt(pl.position), "dir", pl.direction, "rails", table.concat(near, " "),
      "| existing", #signals > 0 and table.concat(signals, " ") or "none")
  end
end

-- Two straight rails: the tiniest gap between two junction pieces.
local CLUMP_DISTANCE = 4
local EXPECTED_KIND = { entry = "chain", internal = "chain", boundary = true, two_way_entry = "chain", two_way_exit = "chain", exit = "rail", stacker_exit = "rail", mainline = "rail", loop = "rail" }
-- Signals sharing a joint on purpose: the inputs of a merge, the branches of a fork.
local SAME_JOINT_ROLES = { entry = "merge", stacker_exit = "merge", exit = "fork" }

-- A signal faces oncoming trains, so travel runs against its direction.
local function travel_vector(direction)
  local angle = direction * math.pi / 8
  return -math.sin(angle), math.cos(angle)
end

-- Two signals this close for the same travel direction are a clump unless
-- they share a merge/fork joint, or they enter and leave one small junction
-- (a crossing or merge a rail or two long: the entry comes first along travel).
local function is_clump(a, b)
  local dx, dy = b.position.x - a.position.x, b.position.y - a.position.y
  if dx * dx + dy * dy > CLUMP_DISTANCE * CLUMP_DISTANCE or a.direction ~= b.direction then return false end
  local joint = SAME_JOINT_ROLES[a.role]
  if joint and joint == SAME_JOINT_ROLES[b.role] then return false end
  local tx, ty = travel_vector(a.direction)
  local ahead = dx * tx + dy * ty -- > 0 when b is downstream of a
  -- Side by side on neighbouring tracks, not one after the other.
  if math.abs(dx * ty - dy * tx) > 1.5 then return false end
  -- Signals in travel order through one zone: entry, internal splits, exit.
  local INTO = { entry = true, stacker_exit = true, internal = true, two_way_entry = true }
  local OUT = { exit = true, internal = true, two_way_exit = true }
  if (INTO[a.role] and OUT[b.role] and ahead > 0)
    or (OUT[a.role] and INTO[b.role] and ahead < 0) then
    return false
  end
  return true
end

local function signal_key(position, rail_layer)
  return string.format("%g,%g,%d", position.x, position.y, rail_layer)
end

-- Invariants of the layout after the plan is applied: placement kinds match
-- their roles (chain in, rail out) and no clumps. Returns the violation count.
local function check_invariants(surface, force, plan)
  local violations = 0
  local signals = {}
  for _, pl in ipairs(plan.placements) do
    signals[#signals + 1] = { kind = pl.kind, role = pl.role, position = pl.position, direction = pl.direction }
    if EXPECTED_KIND[pl.role] ~= pl.kind and EXPECTED_KIND[pl.role] ~= true then
      violations = violations + 1
      out("violation kind", pl.kind, "for role", tostring(pl.role), "at", fmt(pl.position))
    end
  end
  -- Existing signals the plan keeps stand in for a placement: judge them by its role.
  local kept = {}
  for _, pl in ipairs(plan.kept_placements) do
    signals[#signals + 1] = { kind = pl.kind, role = pl.role, position = pl.position, direction = pl.direction }
    kept[signal_key(pl.position, pl.rail_layer)] = true
  end
  local removed = {}
  for _, e in ipairs(plan.removals) do removed[e.unit_number] = true end
  for _, e in ipairs(surface.find_entities_filtered{ area = plan.area, type = rail_graph.SIGNAL_TYPES, force = force }) do
    if not removed[e.unit_number] and not kept[signal_key(e.position, e.rail_layer)] then
      signals[#signals + 1] = { kind = e.type == "rail-chain-signal" and "chain" or "rail", role = "existing",
        position = e.position, direction = e.direction }
    end
  end
  table.sort(signals, function(a, b) return a.position.x < b.position.x end)
  for i = 1, #signals do
    local a = signals[i]
    for j = i + 1, #signals do
      local b = signals[j]
      if b.position.x - a.position.x > CLUMP_DISTANCE then break end
      if is_clump(a, b) then
        violations = violations + 1
        out("violation clump", a.kind .. "/" .. tostring(a.role), fmt(a.position), b.kind .. "/" .. tostring(b.role), fmt(b.position), "dir", a.direction)
      end
    end
  end
  return violations
end

local function unit(dir)
  local angle = dir * math.pi / 8
  return math.sin(angle), -math.cos(angle)
end

local function dist2(a, b) return (a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 end

-- Travel end per rail unit number, as the planner infers it.
local function travel_ends(surface, force, area, length)
  local rails, stops = planner.collect(surface, force, area)
  local graph = rail_graph.build(rails)
  local signals = rail_graph.index_signals(surface, force, area)
  local toward = direction.resolve(graph, signals, stops, {
    surface = surface, force = force, drive_side = settings.global["atm-drive-side"].value })
  local by_unit = {}
  for i, rail in ipairs(rails) do by_unit[rail.unit_number] = toward[i] end
  return by_unit
end

-- Builds the plan for real (instant mode on this copy) and, on the next
-- tick once rail blocks have updated, checks every new signal: it was
-- placed, kept its direction, attached to a rail (the engine builds signals
-- on joints under another rail but never attaches them), and guards trains
-- travelling the way the planner says the rail runs.
local pending_checks = {}

local function segment_distance(p, a, b)
  local dx, dy = b.x - a.x, b.y - a.y
  local len2 = dx * dx + dy * dy
  local t = len2 > 0 and math.max(0, math.min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2)) or 0
  return math.sqrt((a.x + t * dx - p.x) ^ 2 + (a.y + t * dy - p.y) ^ 2)
end

-- Distance from a signal to the nearest centre line of a same-layer track
-- that has no end at the signal's joint (signals sit 1.5 from their own).
local function clearance(surface, pl)
  local best = math.huge
  for _, rail in ipairs(surface.find_entities_filtered{ position = pl.position, radius = 5, type = rail_graph.RAIL_TYPES }) do
    local a = rail.get_rail_end(defines.rail_direction.front).location
    local b = rail.get_rail_end(defines.rail_direction.back).location
    local meets = dist2(a.position, pl.joint.position) < 1e-4 or dist2(b.position, pl.joint.position) < 1e-4
    if a.rail_layer == pl.rail_layer and b.rail_layer == pl.rail_layer and not meets then
      local shape = clusters.rail_shape(a, b)
      for k = 1, #shape - 1 do best = math.min(best, segment_distance(pl.position, shape[k], shape[k + 1])) end
    end
  end
  return best
end

local CONNECTIONS = { defines.rail_connection_direction.left, defines.rail_connection_direction.straight,
  defines.rail_connection_direction.right }

-- Walks the engine's rail block around a train stop. Returns the position
-- of a fork or merge inside it, or nil: a train waiting at the stop would
-- then block every other path through that junction.
local function junction_in_stop_block(stop)
  local start = stop.connected_rail
  if not start then return nil end
  local seen, queue = { [start.unit_number] = true }, { start }
  while #queue > 0 do
    local rail = table.remove(queue)
    for _, re in ipairs({ defines.rail_direction.front, defines.rail_direction.back }) do
      local rail_end = rail.get_rail_end(re)
      local next_rails = {}
      for _, c in ipairs(CONNECTIONS) do
        local cursor = rail_end.make_copy()
        if cursor.move_forward(c) and cursor.rail.is_rail_in_same_rail_block_as(start) then
          next_rails[#next_rails + 1] = cursor.rail
        end
      end
      -- Every rail is walked at both ends, so a merge shows up as a fork
      -- seen from the rail past it.
      if #next_rails > 1 then return rail_end.location.position end
      for _, other in ipairs(next_rails) do
        if not seen[other.unit_number] then
          seen[other.unit_number] = true
          queue[#queue + 1] = other
        end
      end
    end
  end
  return nil
end

-- True when the signal separates nothing: removing it (for a moment; the
-- engine updates rail blocks at once) merges no two rails around it that
-- were in different blocks. Exact, whichever joint the signal belongs to
-- (on short legacy diagonals one spot serves both ends of a rail).
-- (Radius 10: a rail ramp is 16 tiles long, its centre 8 from its ends.)
local function splits_nothing(surface, e)
  local rails = surface.find_entities_filtered{ position = e.position, radius = 10, type = rail_graph.RAIL_TYPES }
  local apart = {}
  for i = 1, #rails do
    for j = i + 1, #rails do
      if not rails[i].is_rail_in_same_rail_block_as(rails[j]) then apart[#apart + 1] = { rails[i], rails[j] } end
    end
  end
  -- A signal facing the other way on the same rail is its partner at a
  -- two-way joint: the pair splits the joint together, so both go.
  local own = {}
  for _, r in ipairs(e.get_connected_rails()) do own[r.unit_number] = true end
  local gone = { e }
  for _, o in ipairs(surface.find_entities_filtered{ position = e.position, radius = 4, type = rail_graph.SIGNAL_TYPES }) do
    if o ~= e and (o.direction - e.direction) % 16 == 8 then
      for _, r in ipairs(o.get_connected_rails()) do
        if own[r.unit_number] then gone[#gone + 1] = o; break end
      end
    end
  end
  local specs = {}
  for _, g in ipairs(gone) do
    specs[#specs + 1] = { name = g.name, position = g.position, direction = g.direction, rail_layer = g.rail_layer, force = g.force }
    g.destroy()
  end
  local merged = false
  for _, pair in ipairs(apart) do
    if pair[1].is_rail_in_same_rail_block_as(pair[2]) then merged = true; break end
  end
  local back = surface.create_entity(specs[1])
  for k = 2, #specs do surface.create_entity(specs[k]) end
  return not merged, back
end

-- Instant builds place signals by script, which accepts some spots the
-- engine refuses for construction robots (and players): the signal would
-- stay a ghost forever. Asks the engine with the signal lifted; returns the
-- answer and the rebuilt signal. can_place_entity takes no rail layer and
-- checks the ground, so elevated signals are not checked.
local function bots_can_build(surface, e)
  if e.rail_layer ~= defines.rail_layer.ground then return true, e end
  local spec = { name = e.name, position = e.position, direction = e.direction, rail_layer = e.rail_layer, force = e.force }
  e.destroy()
  local ok = surface.can_place_entity { name = spec.name, position = spec.position, direction = spec.direction,
    force = spec.force, build_check_type = defines.build_check_type.ghost_revive }
  return ok, surface.create_entity(spec)
end

-- Every consecutive pair of stations in every train schedule on the
-- surface: "from" stop entities, "to" station name. Sorted for stable output.
local function schedule_legs(surface)
  local stops_by_name = {}
  for _, stop in ipairs(game.train_manager.get_train_stops { surface = surface }) do
    stops_by_name[stop.backer_name] = stops_by_name[stop.backer_name] or {}
    table.insert(stops_by_name[stop.backer_name], stop)
  end
  local legs, seen = {}, {}
  for _, train in ipairs(game.train_manager.get_trains { surface = surface }) do
    local schedule = train.get_schedule()
    local n = schedule.get_record_count()
    local names = {}
    for k = 1, n do
      local r = schedule.get_record({ schedule_index = k })
      if r and r.station then names[#names + 1] = r.station end
    end
    for k = 1, #names do
      local from, to = names[k], names[k % #names + 1]
      local key = from .. "->" .. to
      if from ~= to and not seen[key] and stops_by_name[from] and stops_by_name[to] then
        seen[key] = true
        legs[#legs + 1] = { key = key, from = stops_by_name[from], to = stops_by_name[to] }
      end
    end
  end
  table.sort(legs, function(a, b) return a.key < b.key end)
  return legs
end

-- For each leg: can a train leaving any "from" stop (the way the stop
-- faces) reach any "to" stop? Returns key -> bool.
local function leg_reachability(legs)
  local result = {}
  for _, leg in ipairs(legs) do
    local starts = {}
    for _, stop in ipairs(leg.from) do
      if stop.valid and stop.connected_rail then
        starts[#starts + 1] = { rail = stop.connected_rail, direction = stop.connected_rail_direction, is_front = true }
      end
    end
    local goals = {}
    for _, stop in ipairs(leg.to) do if stop.valid and stop.connected_rail then goals[#goals + 1] = stop end end
    if #starts > 0 and #goals > 0 then
      local r = game.train_manager.request_train_path { type = "path", starts = starts, goals = goals,
        steps_limit = 1000000, return_path = true }
      result[leg.key] = r.found_path
      result[leg.key .. "#path"] = r.path
    end
  end
  return result
end

local function shape_length(shape)
  local length = 0
  for k = 1, #shape - 1 do length = length + math.sqrt(dist2(shape[k], shape[k + 1])) end
  return length
end

local function segments_cross(a, b, c, d)
  local function side(p, q, r) return (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x) end
  local d1, d2 = side(c, d, a), side(c, d, b)
  local d3, d4 = side(a, b, c), side(a, b, d)
  return ((d1 > 0 and d2 < 0) or (d1 < 0 and d2 > 0)) and ((d3 > 0 and d4 < 0) or (d3 < 0 and d4 > 0))
end

-- Rails of the plan that cross another rail (centre lines intersect away
-- from any shared joint).
local function crossing_rails(surface, rails)
  local shapes, result = {}, {}
  local function shape(rail)
    local s = shapes[rail.unit_number]
    if not s then
      s = clusters.rail_shape(rail.get_rail_end(defines.rail_direction.front).location,
        rail.get_rail_end(defines.rail_direction.back).location)
      shapes[rail.unit_number] = s
    end
    return s
  end
  for _, rail in ipairs(rails) do
    if rail.valid then
      local p = shape(rail)
      for _, other in ipairs(surface.find_entities_filtered{ position = rail.position, radius = 6, type = rail_graph.RAIL_TYPES }) do
        if other ~= rail and other.get_rail_end(defines.rail_direction.front).location.rail_layer
            == rail.get_rail_end(defines.rail_direction.front).location.rail_layer then
          local q = shape(other)
          for k = 1, #p - 1 do
            for m = 1, #q - 1 do
              if segments_cross(p[k], p[k + 1], q[m], q[m + 1]) then result[rail.unit_number] = rail end
            end
          end
        end
      end
    end
  end
  return result, shape
end

-- Long crossing blocks: from every crossing rail, walks the rails of its
-- engine block (through joints, either way) and reports blocks reaching
-- more than TAIL tiles past the crossing. A train holds the crossing until
-- it clears the whole block, so a long tail costs throughput.
local TAIL = 16
local function crossing_tails(surface, plan)
  local crossing, shape = crossing_rails(surface, plan.rails)
  local units = {}
  for unit in pairs(crossing) do units[#units + 1] = unit end
  table.sort(units)
  local reported, long = {}, 0
  for _, unit in ipairs(units) do
    local start = crossing[unit]
    if not reported[unit] then
      local dist, queue, far, far_d = { [unit] = 0 }, { start }, start, 0
      local head = 1
      while head <= #queue do
        local rail = queue[head]; head = head + 1
        local d = dist[rail.unit_number]
        if crossing[rail.unit_number] then reported[rail.unit_number] = true; d = 0; dist[rail.unit_number] = 0 end
        for _, re in ipairs({ defines.rail_direction.front, defines.rail_direction.back }) do
          for _, c in ipairs(CONNECTIONS) do
            local cursor = rail.get_rail_end(re).make_copy()
            if cursor.move_forward(c) and cursor.rail.is_rail_in_same_rail_block_as(start) then
              local nd = d + shape_length(shape(cursor.rail))
              local seen = dist[cursor.rail.unit_number]
              if (not seen or nd < seen) and not crossing[cursor.rail.unit_number] then
                dist[cursor.rail.unit_number] = nd
                queue[#queue + 1] = cursor.rail
                if nd > far_d then far, far_d = cursor.rail, nd end
              elseif not seen then
                dist[cursor.rail.unit_number] = 0
                queue[#queue + 1] = cursor.rail
              end
            end
          end
        end
      end
      if far_d > TAIL then
        long = long + 1
        out("long_crossing_block at", fmt(start.position), "reaches", string.format("%.0f", far_d), "tiles to", fmt(far.position))
      end
    end
  end
  out("crossing_blocks_with_long_tail", long)
end

local function check_built(surface, force, plan, toward)
  -- Signals sit beside the rails, so look a little past the rail bounding box.
  local a = plan.area
  local scan = { left_top = { x = a.left_top.x - 4, y = a.left_top.y - 4 },
    right_bottom = { x = a.right_bottom.x + 4, y = a.right_bottom.y + 4 } }
  local before = {}
  for _, e in ipairs(surface.find_entities_filtered{ area = scan, type = rail_graph.SIGNAL_TYPES, force = force }) do
    before[e.unit_number] = true
  end
  local legs = schedule_legs(surface)
  local reach_before = leg_reachability(legs)
  executor.execute(nil, plan, { instant = true })

  pending_checks[#pending_checks + 1] = function()
    out("built_check", surface.name)
    local failed = 0
    for _, w in ipairs(plan.warnings) do
      if w.kind == "place_failed" then
        failed = failed + 1
        out("violation place_failed", fmt(w.position))
      end
    end
    local planned = {}
    for _, pl in ipairs(plan.placements) do planned[signal_key(pl.position, pl.rail_layer)] = pl end
    local built, turned, detached, wrong_way, crowded, useless, unbuildable = 0, 0, 0, 0, 0, 0, 0
    local found = {}
    for _, e in ipairs(surface.find_entities_filtered{ area = scan, type = rail_graph.SIGNAL_TYPES, force = force }) do
      found[#found + 1] = { e = e, position = e.position, direction = e.direction, new = not before[e.unit_number] }
    end
    for _, f in ipairs(found) do
      -- splits_nothing rebuilds a signal's partner: look it up again.
      local e = f.e.valid and f.e or surface.find_entities_filtered{ position = f.position, radius = 0.1,
        type = rail_graph.SIGNAL_TYPES, direction = f.direction }[1]
      local pl = e and planned[signal_key(e.position, e.rail_layer)]
      if pl and f.new then
        local label = pl.kind .. "/" .. tostring(pl.role)
        built = built + 1
        if e.direction ~= pl.direction then
          turned = turned + 1
          out("violation turned", label, fmt(e.position), pl.direction, "->", e.direction)
        end
        local useless_here
        useless_here, e = splits_nothing(surface, e)
        if useless_here then
          useless = useless + 1
          out("violation splits_nothing", label, fmt(e.position))
        end
        local buildable
        buildable, e = bots_can_build(surface, e)
        if not buildable then
          unbuildable = unbuildable + 1
          out("violation unbuildable", label, fmt(e.position), "dir", e.direction)
        end
        local room = clearance(surface, pl)
        if room < 1.45 then
          crowded = crowded + 1
          out("violation on_other_track", label, fmt(e.position), string.format("%.2f", room))
        end
        local rails = e.get_connected_rails()
        if #rails == 0 then
          detached = detached + 1
          out("violation detached", label, fmt(e.position), "dir", e.direction)
        end
        -- Signals face oncoming trains: travel runs against the facing.
        local sx, sy = unit(e.direction)
        sx, sy = -sx, -sy
        local agrees, known = false, false
        for _, rail in ipairs(rails) do
          local t = toward[rail.unit_number]
          if t then
            known = true
            local near_end, best = nil, math.huge
            for _, re in ipairs({ defines.rail_direction.front, defines.rail_direction.back }) do
              local d = dist2(rail.get_rail_end(re).location.position, e.position)
              if d < best then near_end, best = re, d end
            end
            local tx, ty = unit(rail.get_rail_end(near_end).location.direction)
            if near_end ~= t then tx, ty = -tx, -ty end
            if tx * sx + ty * sy > 0 then agrees = true end
          end
        end
        -- Edge signals stand on rails outside the selection: direction unknown.
        if known and not agrees then
          wrong_way = wrong_way + 1
          out("violation wrong_way", label, fmt(e.position), "dir", e.direction)
        end
      end
    end
    local blocked_stops = 0
    for _, stop in ipairs(plan.stops) do
      if stop.valid then
        local at = junction_in_stop_block(stop)
        if at then
          blocked_stops = blocked_stops + 1
          out("violation junction_in_station_block", stop.backer_name, fmt(stop.position), "junction", fmt(at))
        end
      end
    end
    out("stations", #plan.stops, "with_junction_in_block", blocked_stops)
    crossing_tails(surface, plan)
    local reach_after = leg_reachability(legs)
    local lost, reachable = 0, 0
    for _, leg in ipairs(legs) do
      if reach_before[leg.key] then
        reachable = reachable + 1
        if not reach_after[leg.key] then
          lost = lost + 1
          out("violation route_lost", leg.key)
          local path = reach_before[leg.key .. "#path"] or {}
          local shown = 0
          for k = 1, #path - 1 do
            local r, nxt = path[k], path[k + 1]
            -- Travel leaves r through the end it shares with the next rail.
            local leave
            for _, re in ipairs({ defines.rail_direction.front, defines.rail_direction.back }) do
              local p = r.get_rail_end(re).location.position
              for _, re2 in ipairs({ defines.rail_direction.front, defines.rail_direction.back }) do
                if dist2(p, nxt.get_rail_end(re2).location.position) < 1e-4 then leave = re end
              end
            end
            local t = toward[r.unit_number]
            if leave and t ~= leave and shown < 6 then
              shown = shown + 1
              out("   against plan", r.name, fmt(r.position), "planned toward", tostring(t), "path leaves", leave)
            end
          end
        end
      end
    end
    out("routes", #legs, "reachable_before", reachable, "lost", lost)
    out("built", built, "of", #plan.placements, "place_failed", failed, "turned", turned,
      "detached", detached, "wrong_way", wrong_way, "on_other_track", crowded,
      "splits_nothing", useless, "unbuildable", unbuildable)
  end
end

local function check_surface(surface, force)
  local all = surface.find_entities_filtered{ type = rail_graph.RAIL_TYPES, force = force }
  if #all == 0 then return end
  local area = bbox(all)
  local rails, stops = planner.collect(surface, force, area)
  local length = train_length.detect(surface, force, rails, stops)
  local plan = planner.plan(surface, force, area, { train_length = length })
  local toward = travel_ends(surface, force, area, length)

  local skipped, kinds = { two_way = 0, unknown_direction = 0 }, {}
  for _, w in ipairs(plan.warnings) do
    kinds[w.kind] = (kinds[w.kind] or 0) + 1
    if skipped[w.kind] then skipped[w.kind] = skipped[w.kind] + #(w.rails or {}) end
  end
  local chain = 0
  for _, pl in ipairs(plan.placements) do if pl.kind == "chain" then chain = chain + 1 end end

  out("surface", surface.name, "force", force.name, "train_length", string.format("%.1f", length))
  out("rails", #rails, "one_way", #plan.rails, "two_way", skipped.two_way, "unknown", skipped.unknown_direction)
  out("placements", #plan.placements, "rail", #plan.placements - chain, "chain", chain,
    "removals", #plan.removals, "kept", plan.stats.kept, "clusters", plan.stats.clusters)
  local names = {}
  for kind in pairs(kinds) do names[#names + 1] = kind end
  table.sort(names)
  for _, kind in ipairs(names) do out("warning", kind, kinds[kind]) end
  for _, w in ipairs(plan.warnings) do
    if w.kind == "two_way" then
      local box = bbox(w.rails or {})
      out("two_way_at", fmt(box.left_top), "to", fmt(box.right_bottom), "rails", #(w.rails or {}))
    end
  end
  out("invariant_violations", check_invariants(surface, force, plan))
  spot_check(surface, force, plan.placements)
  local internal = 0
  for _, pl in ipairs(plan.placements) do if pl.role == "internal" then internal = internal + 1 end end
  out("internal_splits", internal)
  check_built(surface, force, plan, toward)
end

script.on_event(defines.events.on_tick, function()
  if storage.atm_check_done then
    -- Rail blocks settle a tick or two after a big rebuild; check after 3.
    storage.atm_wait = (storage.atm_wait or 0) + 1
    if #pending_checks > 0 and storage.atm_wait >= 3 then
      for _, check in ipairs(pending_checks) do check() end
      pending_checks = {}
      out("DONE")
    end
    return
  end
  storage.atm_check_done = true
  local surfaces = {}
  for _, surface in pairs(game.surfaces) do surfaces[#surfaces + 1] = surface end
  table.sort(surfaces, function(a, b) return a.index < b.index end)
  for _, surface in ipairs(surfaces) do
    for _, force in pairs(game.forces) do check_surface(surface, force) end
  end
  if #pending_checks == 0 then out("DONE") end
end)
