-- Signal layout planner. Reads the world, never modifies it.
-- See DESIGN.md "Planner algorithm" for the rules implemented here.
local rail_graph = require("scripts.rail_graph")
local direction = require("scripts.direction")
local clusters = require("scripts.clusters")

local M = {}

local DEFAULT_TRAIN_LENGTH = 30
local MIN_GAP_BLOCK = 12 -- tiles; shorter gaps inside a zone get no block of their own

M.collect = rail_graph.collect

local function copy_position(p) return { x = p.x, y = p.y } end

-- One warning per connected group of rails sharing an excluded status.
local function excluded_warnings(graph, status, warnings)
  local grouped = {}
  for i = 1, #graph.rails do
    local kind = status[i]
    if kind ~= "one_way" and not grouped[i] then
      local group, stack = {}, { i }
      grouped[i] = true
      while #stack > 0 do
        local r = table.remove(stack)
        group[#group + 1] = r
        for _, rail_end in ipairs(rail_graph.ENDS) do
          for _, nb in ipairs(graph.ends[r][rail_end].neighbours) do
            local j = nb.index
            if j and not grouped[j] and status[j] == kind then
              grouped[j] = true
              stack[#stack + 1] = j
            end
          end
        end
      end
      table.sort(group)
      local rails = {}
      for _, r in ipairs(group) do rails[#rails + 1] = graph.rails[r] end
      warnings[#warnings + 1] = {
        kind = (kind == "two_way") and "two_way" or "unknown_direction",
        position = copy_position(graph.rails[group[1]].position),
        rails = rails,
      }
    end
  end
end

-- A rail end is interior when every rail connected there is processed.
local function is_interior(info, processed)
  if #info.neighbours == 0 then return false end
  for _, nb in ipairs(info.neighbours) do
    if not (nb.index and processed[nb.index]) then return false end
  end
  return true
end

-- Walks a simple (unbranched) path of non-cluster rails starting at `start`.
local function walk(ctx, start)
  local path = { rails = {}, dists = {}, start = start }
  local dist, cur = 0, start
  while true do
    ctx.visited[cur] = true
    dist = dist + ctx.graph.rails[cur].rail_length
    path.rails[#path.rails + 1] = cur
    path.dists[#path.dists + 1] = dist
    local nbs = ctx.graph.ends[cur][ctx.toward[cur]].neighbours
    local j = nbs[1] and nbs[1].index
    if #nbs == 0 then
      path.end_kind = "dead_end"
      break
    elseif not (j and ctx.processed[j]) then
      path.end_kind = "boundary"
      break
    elseif ctx.cluster_of[j] then
      path.end_kind = "entry"
      path.end_cluster = ctx.cluster_of[j]
      break
    elseif ctx.visited[j] then
      path.end_kind = "loop"
      break
    end
    cur = j
  end
  path.length = dist
  return path
end

local function find_paths(ctx)
  local graph = ctx.graph
  local paths = {}
  for i = 1, #graph.rails do
    if ctx.processed[i] and not ctx.cluster_of[i] then
      local back = graph.ends[i][rail_graph.other_end(ctx.toward[i])]
      local pred = back.neighbours[1]
      local pred_index = pred and pred.index
      local pred_is_path = pred_index and ctx.processed[pred_index] and not ctx.cluster_of[pred_index]
      if not pred_is_path then
        local path = walk(ctx, i)
        path.start_kind = (pred_index and ctx.processed[pred_index]) and "exit" or "boundary"
        paths[#paths + 1] = path
      end
    end
  end
  -- Whatever is left are pure loops without any junction.
  for i = 1, #graph.rails do
    if ctx.processed[i] and not ctx.cluster_of[i] and not ctx.visited[i] then
      local path = walk(ctx, i)
      path.start_kind = "loop"
      paths[#paths + 1] = path
    end
  end
  return paths
end

-- Distances along the path at which a train stop's rail ends.
local function stop_distances(ctx, path)
  local result = {}
  for k, r in ipairs(path.rails) do
    if ctx.stop_rails[r] then result[#result + 1] = path.dists[k] end
  end
  return result
end

-- The cluster a path leaves from (paths starting at an exit only).
local function start_cluster(ctx, path)
  local back = ctx.graph.ends[path.start][rail_graph.other_end(ctx.toward[path.start])]
  return ctx.cluster_of[back.neighbours[1].index]
end

-- A cluster feeds a station (it is a stacker merge) when every path leaving
-- it reaches a train stop within two train lengths. A merge followed by a
-- long line that happens to end at a terminus is an ordinary junction.
local function station_feeding(ctx, paths)
  local feeds = {}
  for _, path in ipairs(paths) do
    if path.start_kind == "exit" then
      local c = start_cluster(ctx, path)
      local first_stop = stop_distances(ctx, path)[1]
      local reaches_stop = first_stop ~= nil and first_stop <= 2 * ctx.train_length
      feeds[c] = reaches_stop and (feeds[c] ~= false)
    end
  end
  return feeds
end

-- Junctions closer than a train length form one zone: the short track
-- between them joins both clusters, so trains chain through instead of
-- stopping in a block they do not fit. Inside the zone each junction stays
-- its own block (sub_of), so a chain signal where a train leaves a junction
-- frees it for the next. A gap with a train stop, or one long enough to be
-- worth a block, becomes a block of its own: otherwise a train waiting at a
-- station siding between a fork and a merge would hold the bypass beside it.
-- Shorter gaps join the junction they lead into (a block there would put
-- two signals a few tiles apart). Stacker lanes into a station-feeding
-- cluster stay separate (they get rail signals at their exits), but a gap
-- shorter than half a train is too short to be a waiting lane.
-- Merges one such gap per call (cluster ids change, so paths must be
-- rebuilt); returns true when it merged something.
local function merge_short_gaps(ctx, paths, feeds_station)
  for _, path in ipairs(paths) do
    if path.start_kind == "exit" and path.end_kind == "entry"
      and path.length < ctx.train_length
      and (path.length < ctx.train_length / 2 or not feeds_station[path.end_cluster]) then
      local from, to = start_cluster(ctx, path), path.end_cluster
      for i, c in pairs(ctx.cluster_of) do
        if c == to then ctx.cluster_of[i] = from end
      end
      local last = path.rails[#path.rails]
      local sub = ctx.sub_of[ctx.graph.ends[last][ctx.toward[last]].neighbours[1].index]
      if #stop_distances(ctx, path) > 0 or path.length >= MIN_GAP_BLOCK then
        sub = "gap" .. path.start
      end
      for _, r in ipairs(path.rails) do
        ctx.cluster_of[r] = from
        ctx.sub_of[r] = sub
      end
      return true
    end
  end
  return false
end

-- A rail passing within this distance of a joint at an angle covers it.
-- Track running parallel (a neighbouring line) never covers a joint.
local COVER_DISTANCE = 2
local PARALLEL_SINE = 0.09 -- about 5 degrees
-- Signals sit 1.5 tiles beside their own track. One this close to the
-- centre line of a track that does not meet at its joint stands on or
-- against that track: the engine allows it, but it reads as guarding the
-- wrong track.
local CLEARANCE = 1.45

local function segment_distance(p, a, b)
  local dx, dy = b.x - a.x, b.y - a.y
  local len2 = dx * dx + dy * dy
  local t = len2 > 0 and math.max(0, math.min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2)) or 0
  local x, y = a.x + t * dx - p.x, a.y + t * dy - p.y
  return math.sqrt(x * x + y * y)
end

local function at_angle(a, b, direction)
  local angle = direction * math.pi / 8
  local ux, uy = math.sin(angle), -math.cos(angle)
  local dx, dy = b.x - a.x, b.y - a.y
  local len = math.sqrt(dx * dx + dy * dy)
  return len > 0 and math.abs(dx * uy - dy * ux) / len > PARALLEL_SINE
end

-- True when a rail on the same layer passes over the joint without joining
-- it, as where a curve leaves a straight or another track crosses right at
-- the joint: the engine lets a signal be built there, but it never attaches
-- to the rails.
local function joint_covered(surface, joint, shape_of)
  local p = joint.position
  for _, rail in ipairs(surface.find_entities_filtered { position = p, radius = 4, type = rail_graph.RAIL_TYPES }) do
    local a, b, shape = shape_of(rail)
    local function joins(e)
      return segment_distance(p, e.position, e.position) < 0.01 and (e.direction - joint.direction) % 8 == 0
    end
    local ends_here = joins(a) or joins(b)
    if a.rail_layer == joint.rail_layer and b.rail_layer == joint.rail_layer and not ends_here then
      for k = 1, #shape - 1 do
        if segment_distance(p, shape[k], shape[k + 1]) < COVER_DISTANCE
          and at_angle(shape[k], shape[k + 1], joint.direction) then
          return true
        end
      end
    end
  end
  return false
end

-- True when the signal spot is on a track that does not meet at the joint.
local function on_other_track(surface, loc, joint, shape_of)
  local p = loc.position
  for _, rail in ipairs(surface.find_entities_filtered { position = p, radius = 4, type = rail_graph.RAIL_TYPES }) do
    local a, b, shape = shape_of(rail)
    local meets = segment_distance(joint.position, a.position, a.position) < 0.01
      or segment_distance(joint.position, b.position, b.position) < 0.01
    if a.rail_layer == loc.rail_layer and b.rail_layer == loc.rail_layer and not meets then
      for k = 1, #shape - 1 do
        if segment_distance(p, shape[k], shape[k + 1]) < CLEARANCE then return true end
      end
    end
  end
  return false
end

-- Where a signal guarding trains leaving through a rail end goes, or nil
-- when the joint cannot take one. The joint must not lie under another rail.
-- The engine offers a main spot and sometimes an alternative; the first one
-- clear of other tracks and of other entities wins (a signal already there
-- proves the spot; can_place_entity has no rail layer, so elevated spots
-- skip that check).
local function new_spot_finder(surface, force, signals)
  local shapes, cache = {}, {}
  local function shape_of(rail)
    local entry = shapes[rail.unit_number]
    if not entry then
      local a = rail.get_rail_end(defines.rail_direction.front).location
      local b = rail.get_rail_end(defines.rail_direction.back).location
      entry = { a, b, clusters.rail_shape(a, b) }
      shapes[rail.unit_number] = entry
    end
    return entry[1], entry[2], entry[3]
  end
  local function usable(loc, joint)
    return not on_other_track(surface, loc, joint, shape_of)
      and (loc.rail_layer ~= 0 or #signals.at(loc) > 0 or surface.can_place_entity {
        name = "rail-signal", position = loc.position, direction = loc.direction,
        force = force, build_check_type = defines.build_check_type.script_ghost,
      })
  end
  return function(info)
    local key = rail_graph.location_key(info.out_loc)
    if cache[key] == nil then
      cache[key] = false
      if not joint_covered(surface, info.location, shape_of) then
        for _, loc in ipairs({ info.out_loc, info.alt_out_loc }) do
          if usable(loc, info.location) then
            cache[key] = loc
            break
          end
        end
      end
    end
    return cache[key] or nil
  end
end

-- A junction whose entry or exit joint cannot hold a signal takes in the
-- rail beyond it, so the signal moves to the next usable joint. Junctions
-- that grow into each other share a zone but stay separate blocks: sub_of
-- keeps the junction, cluster_of becomes the zone.
local function grow_clusters(ctx, spot_for)
  local graph, cluster_of = ctx.graph, ctx.cluster_of
  local grown = true
  while grown do
    grown = false
    for i = 1, #graph.rails do
      local info = graph.ends[i][ctx.toward[i]]
      if ctx.processed[i] and is_interior(info, ctx.processed) and not spot_for(info) then
        for _, nb in ipairs(info.neighbours) do
          local j = nb.index
          if cluster_of[i] and not cluster_of[j] then
            cluster_of[j] = cluster_of[i]
            grown = true
          elseif cluster_of[j] and not cluster_of[i] then
            cluster_of[i] = cluster_of[j]
            grown = true
          end
        end
      end
    end
  end
  local sub_of = {}
  for i, c in pairs(cluster_of) do sub_of[i] = c end
  for i = 1, #graph.rails do
    local c = cluster_of[i]
    if c then
      for _, nb in ipairs(graph.ends[i][ctx.toward[i]].neighbours) do
        local other = nb.index and cluster_of[nb.index]
        if other and other ~= c then
          for k, ck in pairs(cluster_of) do
            if ck == other then cluster_of[k] = c end
          end
        end
      end
    end
  end
  return sub_of
end

-- Rails closer than this (centre lines), away from a joint they share,
-- overlap: the engine puts overlapping and crossing rails in one block.
local OVERLAP = 1.2
local SHARED_JOINT_RADIUS = 1.5

local function segments_distance(a, b, c, d)
  local function cross(o, p, q) return (p.x - o.x) * (q.y - o.y) - (p.y - o.y) * (q.x - o.x) end
  local d1, d2, d3, d4 = cross(a, b, c), cross(a, b, d), cross(c, d, a), cross(c, d, b)
  if ((d1 > 0) ~= (d2 > 0)) and ((d3 > 0) ~= (d4 > 0)) then return 0 end
  return math.min(segment_distance(a, c, d), segment_distance(b, c, d),
    segment_distance(c, a, b), segment_distance(d, a, b))
end

local function near_any(p, joints)
  for _, j in ipairs(joints) do
    if (p.x - j.x) ^ 2 + (p.y - j.y) ^ 2 < SHARED_JOINT_RADIUS ^ 2 then return true end
  end
  return false
end

-- True when rails i and j overlap or cross away from joints they share.
local function rails_overlap(graph, shapes, i, j)
  local shared = {}
  for _, ei in ipairs(rail_graph.ENDS) do
    for _, ej in ipairs(rail_graph.ENDS) do
      local p, q = graph.ends[i][ei].location.position, graph.ends[j][ej].location.position
      if math.abs(p.x - q.x) < 0.01 and math.abs(p.y - q.y) < 0.01 then shared[#shared + 1] = p end
    end
  end
  local a, b = shapes[i], shapes[j]
  for k = 1, #a - 1 do
    if not (near_any(a[k], shared) and near_any(a[k + 1], shared)) then
      for m = 1, #b - 1 do
        if not (near_any(b[m], shared) and near_any(b[m + 1], shared))
          and segments_distance(a[k], a[k + 1], b[m], b[m + 1]) < OVERLAP then
          return true
        end
      end
    end
  end
  return false
end

-- Straight shapes are subdivided so the shared-joint exclusion stays local.
local function fine_shape(graph, i)
  local a, b = graph.ends[i][rail_graph.ENDS[1]].location, graph.ends[i][rail_graph.ENDS[2]].location
  local shape = clusters.rail_shape(a, b)
  if #shape > 2 then return shape end
  local points = {}
  for k = 0, 4 do
    local t = k / 4
    points[#points + 1] = { x = a.position.x + (b.position.x - a.position.x) * t,
      y = a.position.y + (b.position.y - a.position.y) * t }
  end
  return points
end

-- The engine's rail blocks once `placements` are built: rails join across
-- every joint without a signal, and rails that overlap or cross (in or next
-- to a junction zone) share a block. Returns find(i) -> block root.
local function model_blocks(ctx, placements)
  local graph, processed = ctx.graph, ctx.processed
  local n = #graph.rails
  local parent = {}
  for i = 1, n do parent[i] = i end
  local function find(i)
    while parent[i] ~= i do parent[i] = parent[parent[i]]; i = parent[i] end
    return i
  end
  local function union(i, j) parent[find(i)] = find(j) end

  local signal_joints = {}
  for _, p in ipairs(placements) do
    signal_joints[string.format("%.2f,%.2f,%d", p.joint.position.x, p.joint.position.y, p.rail_layer)] = true
  end
  for i = 1, n do
    if processed[i] then
      for _, rail_end in ipairs(rail_graph.ENDS) do
        local info = graph.ends[i][rail_end]
        local key = string.format("%.2f,%.2f,%d", info.location.position.x, info.location.position.y, info.location.rail_layer)
        if not signal_joints[key] then
          for _, nb in ipairs(info.neighbours) do
            if nb.index and processed[nb.index] then union(i, nb.index) end
          end
        end
      end
    end
  end

  -- Overlaps: only rails in a zone or touching one can overlap another.
  local near_zone, shapes, buckets = {}, {}, {}
  for i = 1, n do
    if processed[i] and ctx.cluster_of[i] then
      near_zone[i] = true
      for _, rail_end in ipairs(rail_graph.ENDS) do
        for _, nb in ipairs(graph.ends[i][rail_end].neighbours) do
          if nb.index and processed[nb.index] then near_zone[nb.index] = true end
        end
      end
    end
  end
  local CELL = 4
  for i = 1, n do
    if near_zone[i] then
      shapes[i] = fine_shape(graph, i)
      local seen = {}
      for _, p in ipairs(shapes[i]) do
        local key = math.floor(p.x / CELL) .. "," .. math.floor(p.y / CELL)
        if not seen[key] then
          seen[key] = true
          buckets[key] = buckets[key] or {}
          table.insert(buckets[key], i)
        end
      end
    end
  end
  local checked = {}
  local keys = {}
  for key in pairs(buckets) do keys[#keys + 1] = key end
  table.sort(keys)
  for _, key in ipairs(keys) do
    local cx, cy = key:match("^(-?%d+),(-?%d+)$")
    cx, cy = tonumber(cx), tonumber(cy)
    for dx = 0, 1 do
      for dy = -1, 1 do
        if dx == 1 or dy >= 0 then
          for _, i in ipairs(buckets[key]) do
            for _, j in ipairs(buckets[(cx + dx) .. "," .. (cy + dy)] or {}) do
              local layer_i = graph.ends[i][rail_graph.ENDS[1]].location.rail_layer
              local layer_j = graph.ends[j][rail_graph.ENDS[1]].location.rail_layer
              local pair = i < j and (i .. "," .. j) or (j .. "," .. i)
              if i ~= j and not checked[pair] and layer_i == layer_j and find(i) ~= find(j) then
                checked[pair] = true
                if rails_overlap(graph, shapes, i, j) then union(i, j) end
              end
            end
          end
        end
      end
    end
  end
  return find
end

local function count_clusters(cluster_of, n)
  local ids, count = {}, 0
  for i = 1, n do
    local c = cluster_of[i]
    if c and not ids[c] then count = count + 1; ids[c] = true end
  end
  return count
end

local function new_placements()
  local list, keys = {}, {}
  local placements = { list = list }
  -- role: "entry" | "exit" | "stacker_exit" (junction transitions),
  -- "internal" (between junctions of one zone),
  -- "mainline" | "loop" (block splits on plain track)
  -- joint: the rail end location the signal guards trains leaving through.
  -- sides: rail index and the rail indexes past the joint (internal splits).
  function placements.add(kind, loc, role, joint, sides)
    local key = rail_graph.location_key(loc)
    if keys[key] then return end
    keys[key] = true
    list[#list + 1] = {
      kind = kind,
      position = copy_position(loc.position),
      direction = loc.direction,
      rail_layer = loc.rail_layer,
      role = role,
      joint = { position = copy_position(joint.position), direction = joint.direction },
      sides = sides,
    }
  end
  return placements
end

local function place_mainline(ctx, path, placements, spot_for)
  local L = ctx.train_length
  local stops = stop_distances(ctx, path)
  local function near_stop(d)
    for _, s in ipairs(stops) do
      if d > s - L and d < s then return true end
    end
    return false
  end
  local needs_room = path.end_kind == "entry" or path.end_kind == "loop"
  local last_index = #path.rails - 1
  if path.end_kind == "loop" then
    -- Close the loop at its starting point so the loop has a fixed origin.
    local r = path.rails[#path.rails]
    local info = ctx.graph.ends[r][ctx.toward[r]]
    local loc = spot_for(info)
    if loc then placements.add("rail", loc, "loop", info.location) end
  end
  local last = 0
  for k = 1, last_index do
    local d = path.dists[k]
    local r = path.rails[k]
    local info = ctx.graph.ends[r][ctx.toward[r]]
    local loc = spot_for(info)
    if d - last >= L and (not needs_room or path.length - d >= L) and not near_stop(d) and loc then
      placements.add("rail", loc, "mainline", info.location)
      last = d
    end
  end
end

local function path_rail_entities(ctx, path)
  local rails = {}
  for _, r in ipairs(path.rails) do rails[#rails + 1] = ctx.graph.rails[r] end
  return rails
end

function M.plan(surface, force, area, opts)
  area = rail_graph.normalize_area(area)
  local train_length = (opts and opts.train_length) or DEFAULT_TRAIN_LENGTH
  local rails, stops = rail_graph.collect(surface, force, area)
  local graph = rail_graph.build(rails)
  local signals = rail_graph.index_signals(surface, force, area)
  local drive_side = (opts and opts.drive_side) or settings.global["atm-drive-side"].value
  local toward, status = direction.resolve(graph, signals, stops,
    { surface = surface, force = force, drive_side = drive_side })
  local warnings = {}
  excluded_warnings(graph, status, warnings)

  local processed = {}
  for i = 1, #rails do processed[i] = status[i] == "one_way" end
  local cluster_of = clusters.find(graph, processed)
  local spot_for = new_spot_finder(surface, force, signals)
  local sub_of = grow_clusters({ graph = graph, toward = toward, processed = processed, cluster_of = cluster_of }, spot_for)

  local stop_rails, plan_stops = {}, {}
  for _, stop in ipairs(stops) do
    local i = graph.index_of[stop.connected_rail.unit_number]
    if processed[i] then
      plan_stops[#plan_stops + 1] = stop
      if toward[i] == stop.connected_rail_direction then stop_rails[i] = true end
    end
  end

  local ctx = {
    graph = graph, toward = toward, processed = processed, cluster_of = cluster_of,
    sub_of = sub_of, stop_rails = stop_rails, train_length = train_length,
  }
  local paths, feeds_station
  while true do
    ctx.visited = {}
    paths = find_paths(ctx)
    feeds_station = station_feeding(ctx, paths)
    if not merge_short_gaps(ctx, paths, feeds_station) then break end
  end
  local cluster_count = count_clusters(cluster_of, #rails)

  local placements = new_placements()

  -- Junction entries (chain, or rail for stacker exits), exits (rail) and
  -- chain signals between the junctions of a zone. An internal split needs
  -- every rail past the joint in another junction: a signal there would
  -- otherwise cut a junction in two.
  for i = 1, #rails do
    if processed[i] then
      local info = graph.ends[i][toward[i]]
      if is_interior(info, processed) then
        local splits = cluster_of[i] ~= nil
        for _, nb in ipairs(info.neighbours) do
          if cluster_of[nb.index] ~= cluster_of[i] or sub_of[nb.index] == sub_of[i] then splits = false end
        end
        local kind, role
        if splits then kind, role = "chain", "internal" end
        for _, nb in ipairs(info.neighbours) do
          local cj = cluster_of[nb.index]
          if not cluster_of[i] and cj then
            if feeds_station[cj] then kind, role = "rail", "stacker_exit" else kind, role = "chain", "entry" end
          elseif cluster_of[i] and not cj then
            kind, role = "rail", "exit"
          end
        end
        local loc = kind and spot_for(info)
        local sides
        if role == "internal" then
          sides = { i }
          for _, nb in ipairs(info.neighbours) do sides[#sides + 1] = nb.index end
        end
        if loc then placements.add(kind, loc, role, info.location, sides) end
      end
    end
  end

  -- Selection edges: every existing signal is removed, so each place where
  -- track leaves or enters the processed rails gets a new signal to keep
  -- the blocks inside apart from the track beyond. Leaving: a chain signal
  -- (the track beyond is unknown; a chain never lets a train stop in it).
  -- Entering from outside the selection: on the rail beyond, a chain into a
  -- junction, else a rail signal.
  for i = 1, #rails do
    if processed[i] then
      local info = graph.ends[i][toward[i]]
      if #info.neighbours > 0 and not is_interior(info, processed) then
        local loc = spot_for(info)
        if loc then placements.add("chain", loc, "boundary", info.location) end
      end
      local back = graph.ends[i][rail_graph.other_end(toward[i])]
      for _, nb in ipairs(back.neighbours) do
        if not nb.index then -- skipped track inside the selection keeps its own signals
          local re = nb.rail.get_rail_end(nb.rail_end)
          local outside = { location = re.location, out_loc = re.out_signal_location,
            alt_out_loc = re.alternative_out_signal_location }
          local loc = spot_for(outside)
          if loc then placements.add(cluster_of[i] and "chain" or "rail", loc, "boundary", re.location) end
        end
      end
    end
  end

  for _, path in ipairs(paths) do
    place_mainline(ctx, path, placements, spot_for)
    if path.start_kind == "exit" and path.end_kind == "entry" and path.length < train_length then
      warnings[#warnings + 1] = {
        kind = feeds_station[path.end_cluster] and "short_stacker_lane" or "short_exit",
        position = copy_position(rails[path.start].position),
        rails = path_rail_entities(ctx, path),
      }
    end
  end

  -- An internal split the engine would merge away (both sides end up in one
  -- block because rails there overlap or cross) only adds a signal that
  -- does nothing; drop it. Dropping one changes no block, so one pass does.
  local block_of = model_blocks(ctx, placements.list)
  local useful = {}
  for _, p in ipairs(placements.list) do
    local keep = true
    if p.role == "internal" then
      keep = false
      for k = 2, #p.sides do
        if block_of(p.sides[k]) ~= block_of(p.sides[1]) then keep = true end
      end
    end
    if keep then useful[#useful + 1] = p end
    p.sides = nil
  end
  placements.list = useful

  -- Every existing signal and signal ghost in the selection goes, unless it
  -- belongs only to skipped (two-way / unknown) track. One that already
  -- matches a placement exactly is left standing instead of being rebuilt.
  local processed_unit = {}
  for i = 1, #rails do
    if processed[i] then processed_unit[rails[i].unit_number] = true end
  end
  local function on_processed_track(entity, attached)
    if #attached > 0 then
      for _, r in ipairs(attached) do
        if processed_unit[r.unit_number] then return true end
      end
      return false
    end
    -- Ghosts and signals attached to nothing: judge by the rails nearby.
    local near = surface.find_entities_filtered { position = entity.position, radius = 3,
      type = rail_graph.RAIL_TYPES, force = force }
    if #near == 0 then return true end
    for _, r in ipairs(near) do
      if processed_unit[r.unit_number] then return true end
    end
    return false
  end
  local candidates = {}
  for _, e in ipairs(surface.find_entities_filtered { area = area, type = rail_graph.SIGNAL_TYPES, force = force }) do
    if on_processed_track(e, e.get_connected_rails()) then
      local kind = e.type == "rail-chain-signal" and "chain" or "rail"
      candidates[#candidates + 1] = { signal = { entity = e }, key = kind .. "|" .. rail_graph.location_key(
        { position = e.position, direction = e.direction, rail_layer = e.rail_layer }) }
    end
  end
  for _, e in ipairs(surface.find_entities_filtered { area = area, type = "entity-ghost",
      ghost_type = rail_graph.SIGNAL_TYPES, force = force }) do
    if on_processed_track(e, {}) then candidates[#candidates + 1] = { signal = { entity = e }, key = "ghost" } end
  end
  table.sort(candidates, function(a, b)
    local p, q = a.signal.entity.position, b.signal.entity.position
    if p.x ~= q.x then return p.x < q.x end
    return p.y < q.y
  end)

  local candidate_by_key = {}
  for n, c in ipairs(candidates) do
    if not candidate_by_key[c.key] then candidate_by_key[c.key] = n end
  end
  local is_candidate = {}
  for _, c in ipairs(candidates) do is_candidate[c.signal.entity.unit_number] = true end
  local kept_candidate, final_placements, kept_placements = {}, {}, {}
  for _, p in ipairs(placements.list) do
    local n = candidate_by_key[p.kind .. "|" .. rail_graph.location_key(p)]
    -- A signal that stays (outside the selection, or on skipped track) on
    -- the spot: leave it alone and place nothing there.
    local staying
    for _, sg in ipairs(signals.at(p)) do
      if not is_candidate[sg.entity.unit_number] then staying = sg end
    end
    if staying then
      if staying.kind == p.kind then kept_placements[#kept_placements + 1] = p end
    elseif n and not kept_candidate[n] then
      kept_candidate[n] = true
      kept_placements[#kept_placements + 1] = p
    else
      final_placements[#final_placements + 1] = p
    end
  end
  local removals = {}
  for n, c in ipairs(candidates) do
    if not kept_candidate[n] then removals[#removals + 1] = c.signal.entity end
  end

  local plan_rails = {}
  for i = 1, #rails do
    if processed[i] then plan_rails[#plan_rails + 1] = rails[i] end
  end

  return {
    surface_index = surface.index,
    force_name = force.name,
    area = area,
    train_length = train_length,
    rails = plan_rails,
    stops = plan_stops,
    removals = removals,
    placements = final_placements,
    warnings = warnings,
    kept_placements = kept_placements, -- existing signals that already match
    stats = { rails = #plan_rails, clusters = cluster_count, kept = #kept_placements },
  }
end

return M
