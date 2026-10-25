-- Signal layout planner. Reads the world, never modifies it.
-- See DESIGN.md "Planner algorithm" for the rules implemented here.
local rail_graph = require("scripts.rail_graph")
local direction = require("scripts.direction")
local clusters = require("scripts.clusters")

local M = {}

local DEFAULT_TRAIN_LENGTH = 30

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
-- stopping in a block they do not fit. Stacker lanes into a station-feeding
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
      for _, r in ipairs(path.rails) do ctx.cluster_of[r] = from end
      return true
    end
  end
  return false
end

local function count_clusters(cluster_of, n)
  local ids, count = {}, 0
  for i = 1, n do
    local c = cluster_of[i]
    if c and not ids[c] then count = count + 1; ids[c] = true end
  end
  return count
end

local function new_placements(protected)
  local list, keys = {}, {}
  local placements = { list = list }
  -- role: "entry" | "exit" | "stacker_exit" (junction transitions),
  -- "mainline" | "loop" (block splits on plain track)
  function placements.add(kind, loc, role)
    local key = rail_graph.location_key(loc)
    if keys[key] or protected[key] then return end
    keys[key] = true
    list[#list + 1] = {
      kind = kind,
      position = copy_position(loc.position),
      direction = loc.direction,
      rail_layer = loc.rail_layer,
      role = role,
    }
  end
  return placements
end

local function place_mainline(ctx, path, placements)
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
    placements.add("rail", ctx.graph.ends[r][ctx.toward[r]].out_loc, "loop")
  end
  local last = 0
  for k = 1, last_index do
    local d = path.dists[k]
    if d - last >= L and (not needs_room or path.length - d >= L) and not near_stop(d) then
      local r = path.rails[k]
      placements.add("rail", ctx.graph.ends[r][ctx.toward[r]].out_loc, "mainline")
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

  local stop_rails, plan_stops = {}, {}
  for _, stop in ipairs(stops) do
    local i = graph.index_of[stop.connected_rail.unit_number]
    if processed[i] then
      plan_stops[#plan_stops + 1] = stop
      if toward[i] == stop.connected_rail_direction then stop_rails[i] = true end
    end
  end

  -- Signal locations at edges (any end touching a non-processed rail) are protected.
  local protected = {}
  for i = 1, #rails do
    if processed[i] then
      for _, rail_end in ipairs(rail_graph.ENDS) do
        local info = graph.ends[i][rail_end]
        if not is_interior(info, processed) then
          for _, loc in ipairs(rail_graph.signal_locations(info)) do
            protected[rail_graph.location_key(loc)] = true
          end
        end
      end
    end
  end

  local ctx = {
    graph = graph, toward = toward, processed = processed, cluster_of = cluster_of,
    stop_rails = stop_rails, train_length = train_length,
  }
  local paths, feeds_station
  while true do
    ctx.visited = {}
    paths = find_paths(ctx)
    feeds_station = station_feeding(ctx, paths)
    if not merge_short_gaps(ctx, paths, feeds_station) then break end
  end
  local cluster_count = count_clusters(cluster_of, #rails)

  local placements = new_placements(protected)

  -- Junction entries (chain, or rail for stacker exits) and exits (rail).
  for i = 1, #rails do
    if processed[i] then
      local info = graph.ends[i][toward[i]]
      if is_interior(info, processed) then
        for _, nb in ipairs(info.neighbours) do
          local cj = cluster_of[nb.index]
          if not cluster_of[i] and cj then
            if feeds_station[cj] then
              placements.add("rail", info.out_loc, "stacker_exit")
            else
              placements.add("chain", info.out_loc, "entry")
            end
          elseif cluster_of[i] and not cj then
            placements.add("rail", info.out_loc, "exit")
          end
        end
      end
    end
  end

  for _, path in ipairs(paths) do
    place_mainline(ctx, path, placements)
    if path.start_kind == "exit" and path.end_kind == "entry" and path.length < train_length then
      warnings[#warnings + 1] = {
        kind = feeds_station[path.end_cluster] and "short_stacker_lane" or "short_exit",
        position = copy_position(rails[path.start].position),
        rails = path_rail_entities(ctx, path),
      }
    end
  end

  -- Existing signals on interior transitions are removed unless reused as-is.
  local candidates, seen = {}, {}
  for i = 1, #rails do
    if processed[i] then
      for _, rail_end in ipairs(rail_graph.ENDS) do
        local info = graph.ends[i][rail_end]
        if is_interior(info, processed) then
          for _, loc in ipairs(rail_graph.signal_locations(info)) do
            for _, s in ipairs(signals.at(loc)) do
              local unit = s.entity.unit_number
              if not seen[unit] and not protected[rail_graph.location_key(loc)] then
                seen[unit] = true
                candidates[#candidates + 1] = { signal = s, key = s.kind .. "|" .. rail_graph.location_key(loc) }
              end
            end
          end
        end
      end
    end
  end

  local candidate_by_key = {}
  for n, c in ipairs(candidates) do
    if not candidate_by_key[c.key] then candidate_by_key[c.key] = n end
  end
  local kept_candidate, final_placements, kept = {}, {}, 0
  for _, p in ipairs(placements.list) do
    local n = candidate_by_key[p.kind .. "|" .. rail_graph.location_key(p)]
    if n and not kept_candidate[n] then
      kept_candidate[n] = true
      kept = kept + 1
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
    stats = { rails = #plan_rails, clusters = cluster_count, kept = kept },
  }
end

return M
