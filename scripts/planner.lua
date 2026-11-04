-- Signal layout planner. Reads the world, never modifies it.
-- See DESIGN.md "Planner algorithm" for the rules implemented here.
local rail_graph = require("scripts.rail_graph")
local direction = require("scripts.direction")
local clusters = require("scripts.clusters")
local train_length_mod = require("scripts.train_length")
local waterways = require("scripts.waterways")

local M = {}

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
      path.into_skipped = j ~= nil -- skipped (two-way) track inside the selection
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
        path.after_two_way = pred_index ~= nil and ctx.two_way[pred_index] == true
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
-- Merges every such gap found in `paths` (one pass; paths must be rebuilt
-- before the next). Returns true when it merged something.
local function merge_short_gaps(ctx, paths, feeds_station)
  local alias, merged = {}, false
  local function root(c)
    while alias[c] do c = alias[c] end
    return c
  end
  for _, path in ipairs(paths) do
    local gap = ctx.tuning.zone_gap or settings.global["atm-zone-gap"].value
    if path.start_kind == "exit" and path.end_kind == "entry"
      and path.length < gap
      and (path.length < gap / 2 or not feeds_station[path.end_cluster]) then
      local from, to = root(start_cluster(ctx, path)), root(path.end_cluster)
      if from ~= to then alias[to] = from end
      local last = path.rails[#path.rails]
      local sub = ctx.sub_of[ctx.graph.ends[last][ctx.toward[last]].neighbours[1].index]
      if #stop_distances(ctx, path) > 0 or path.length >= MIN_GAP_BLOCK then
        sub = "gap" .. path.start
      end
      for _, r in ipairs(path.rails) do
        ctx.cluster_of[r] = from
        ctx.sub_of[r] = sub
      end
      merged = true
    end
  end
  if merged then
    for i, c in pairs(ctx.cluster_of) do ctx.cluster_of[i] = root(c) end
  end
  return merged
end

-- A rail passing within this distance of a joint (without joining it there)
-- covers it. Parallel track is at least 2 tiles away, so it never counts.
-- Measured on a real save (distances come in a few fixed values): the
-- engine attaches a signal when the nearest such rail is 1.0 tiles or more
-- from the joint, and not at 0.96 or less.
local COVER_DISTANCE = 0.98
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
        if segment_distance(p, shape[k], shape[k + 1]) < COVER_DISTANCE then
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

-- Entities (or ghosts) on a ground signal spot (`loc`, a buoy spot when
-- loc.waterway) that would keep the signal from being built: a belt,
-- inserter, pole, train stop, tree...
-- can_place_entity cannot tell: its ghost checks pass over other entities,
-- and its other checks also refuse water, which the executor covers. Rails
-- and signals do not count: the engine places signals beside rails, and
-- every signal in the selection is removed (a placement on one that stays
-- is dropped later). Nor does anything marked for deconstruction.
local IGNORED_TYPES = {}
for _, t in ipairs(rail_graph.RAIL_TYPES) do IGNORED_TYPES[t] = true end
for _, t in ipairs(rail_graph.SIGNAL_TYPES) do IGNORED_TYPES[t] = true end
local function entities_in_the_way(surface, loc)
  local position = loc.position
  local signal = prototypes.entity[waterways.signal_name("rail", loc.waterway)]
  local layers, box = signal.collision_mask.layers, signal.collision_box
  local found = {}
  for _, e in ipairs(surface.find_entities_filtered { area = {
      { position.x + box.left_top.x, position.y + box.left_top.y },
      { position.x + box.right_bottom.x, position.y + box.right_bottom.y } } }) do
    local prototype = e.type == "entity-ghost" and e.ghost_prototype or e.prototype
    if not IGNORED_TYPES[prototype.type] and not e.to_be_deconstructed() then
      for layer in pairs(prototype.collision_mask.layers) do
        if layers[layer] then
          found[#found + 1] = e
          break
        end
      end
    end
  end
  return found
end

-- loc: { position, waterway } (a placement will do).
function M.spot_taken(surface, loc)
  return #entities_in_the_way(surface, loc) > 0
end

-- Whether the force may have `e` demolished to make room for a signal: its
-- own buildings and ghosts, and neutral trees, rocks and the like. Never
-- another force's buildings, characters or vehicles.
local function demolishable(e, force_name)
  if e.type == "character" or e.type == "car" or e.type == "spider-vehicle" then return false end
  if e.type == "entity-ghost" then return e.force.name == force_name end
  if e.force.name ~= force_name and e.force.name ~= "neutral" then return false end
  return e.prototype.mineable_properties.minable
end

-- True when construction robots could never build a signal on the ground
-- spot, though script placement (instant mode) may accept it. The ghost
-- would stay forever. can_place_entity takes no rail layer, so it only
-- checks ground spots: the measured rules in rail_graph
-- (alternative_spots_usable, spots_usable) cover both layers.
-- Spots on water (the executor covers it first) or holding a signal
-- (removed first) are left to the other checks, as the engine refuses
-- those too; ghosts do not count. Buoys (waterway spots) float: a spot on
-- land is refused, even under a signal. So is a rail signal on water the
-- executor must not cover, by a waterway (waterways.keep_water).
local function robots_refuse(surface, force_name, loc)
  if loc.rail_layer ~= defines.rail_layer.ground then return false end
  local water = surface.get_tile(loc.position).collides_with("water_tile")
  if loc.waterway then
    if not water then return true end
  elseif water and not waterways.keep_water(surface, loc.position) then
    return false
  end
  if surface.count_entities_filtered { position = loc.position, radius = 0.5, type = rail_graph.SIGNAL_TYPES } > 0 then
    return false
  end
  return not surface.can_place_entity { name = waterways.signal_name("rail", loc.waterway), position = loc.position,
    direction = loc.direction, force = force_name, build_check_type = defines.build_check_type.ghost_revive }
end

-- End locations and polyline of a rail, cached in the job.
local function shape_of(job, rail)
  local entry = job.spot_shapes[rail.unit_number]
  if not entry then
    local a = rail.get_rail_end(defines.rail_direction.front).location
    local b = rail.get_rail_end(defines.rail_direction.back).location
    entry = { a, b, clusters.rail_shape(a, b) }
    job.spot_shapes[rail.unit_number] = entry
  end
  return entry[1], entry[2], entry[3]
end

-- True when `loc` is a signal spot of a rail end at a joint other than `joint`.
local function spot_of_other_joint(surface, loc, joint)
  local p = loc.position
  local function same(q) return math.abs(q.x - p.x) < 0.01 and math.abs(q.y - p.y) < 0.01 end
  for _, rail in ipairs(surface.find_entities_filtered { position = p, radius = 4, type = rail_graph.RAIL_TYPES }) do
    for _, rail_end in ipairs(rail_graph.ENDS) do
      local re = rail.get_rail_end(rail_end)
      local q = re.location.position
      local here = math.abs(q.x - joint.position.x) < 0.01 and math.abs(q.y - joint.position.y) < 0.01
      if not here and re.location.rail_layer == loc.rail_layer then
        for _, other in ipairs({ re.out_signal_location, re.in_signal_location,
            re.alternative_out_signal_location or false, re.alternative_in_signal_location or false }) do
          if other and same(other.position) then return true end
        end
      end
    end
  end
  return false
end

-- Whether the plan may demolish what stands on `loc` (opts.demolish of
-- M.start: true for every spot, or a set of location keys).
local function may_demolish(job, loc)
  local allowed = job.demolish
  return allowed == true or (type(allowed) == "table" and allowed[rail_graph.location_key(loc)] or false)
end

-- The first usable spot of `spots` for a signal at `joint`, or false. The
-- joint must not lie under another rail; a spot must be clear of other
-- tracks and of other entities, and robots must be able to build there (a
-- signal already there proves the spot; ground entities do not block
-- elevated spots). Where every spot is taken, one whose entities may be
-- demolished (may_demolish) is used, its entities kept in job.blockers.
-- A spot that already holds a signal goes first: keeping it is fewer changes.
-- Each spot carries `owner`, the rail a signal there attaches to, and
-- `waterway` (a buoy goes there); the result is a copy of the location with
-- them.
local function copy_spot(loc)
  return { position = loc.position, direction = loc.direction, rail_layer = loc.rail_layer,
    owner = loc.owner, waterway = loc.waterway }
end

local function usable_spot(job, joint, spots)
  local surface = game.get_surface(job.surface_index)
  local function shape(rail) return shape_of(job, rail) end
  if joint_covered(surface, joint, shape) then return false end
  -- A signal attached there proves the spot; a detached one proves nothing,
  -- nor does a rail signal on a waterway (or a buoy on a rail).
  local function proven(loc)
    for _, sg in ipairs(rail_graph.signals_at(job.signals, loc)) do
      if not sg.ghost and not sg.detached and not sg.wrong then return true end
    end
    return false
  end
  local ordered = {}
  for _, loc in ipairs(spots) do
    if proven(loc) then ordered[#ordered + 1] = loc end
  end
  for _, loc in ipairs(spots) do
    if not proven(loc) then ordered[#ordered + 1] = loc end
  end
  -- The first spot free but for things the player lets us demolish.
  local blocked, blockers
  for _, loc in ipairs(ordered) do
    if not on_other_track(surface, loc, joint, shape) then
      local in_the_way = (proven(loc) or loc.rail_layer ~= 0) and {} or entities_in_the_way(surface, loc)
      if #in_the_way == 0 then
        if proven(loc) or not robots_refuse(surface, job.force_name, loc) then
          return copy_spot(loc)
        end
      elseif not blocked and may_demolish(job, loc) then
        -- The engine's build checks all fail with an entity on the spot, so
        -- they cannot be asked here; the measured rules already left out
        -- the spots robots refuse, and unminable things (cliffs) stay.
        local ok = true
        for _, e in ipairs(in_the_way) do ok = ok and demolishable(e, job.force_name) end
        if ok then blocked, blockers = loc, in_the_way end
      end
    end
  end
  if blocked then
    job.blockers[rail_graph.location_key(blocked)] = blockers
    return copy_spot(blocked)
  end
  return false
end

-- Where a signal guarding trains leaving through a rail end goes, or nil
-- when the joint cannot take one: the end's main spot, else its
-- alternative where robots can build it. Results are cached in the job.
-- Where the track goes on as one rail, that rail's entry spots guard the
-- same trains: on a curve leaving a crossing they can be the only spots
-- clear of the track just crossed. Such a spot can also be a spot of
-- another joint (two lines crossing square): then it is left to that one.
local function spot_for(job, info)
  local key = rail_graph.location_key(info.out_loc)
  local cached = job.spot_cache[key]
  if cached == nil then
    local surface = game.get_surface(job.surface_index)
    local function owned(loc, owner, end_info)
      return { position = loc.position, direction = loc.direction, rail_layer = loc.rail_layer, owner = owner,
        waterway = end_info.waterway }
    end
    local spots = {}
    if info.usable then spots[1] = owned(info.out_loc, info.index, info) end
    if info.alt_out_loc and info.alt_usable then spots[#spots + 1] = owned(info.alt_out_loc, info.index, info) end
    local own = usable_spot(job, info.location, spots)
    local nb = info.neighbours and #info.neighbours == 1 and info.neighbours[1]
    local beyond = nb and nb.index and job.graph.ends[nb.index][nb.rail_end]
    if beyond and #beyond.neighbours == 1 then
      for _, loc in ipairs({ beyond.usable and beyond.in_loc, beyond.alt_usable and beyond.alt_in_loc or false }) do
        if loc and not spot_of_other_joint(surface, loc, info.location) then spots[#spots + 1] = owned(loc, nb.index, beyond) end
      end
    end
    cached = usable_spot(job, info.location, spots)
    -- On the rail beyond: remember this rail's own spot, in case the rail
    -- beyond gets another signal facing the same way (see one_per_rail).
    if cached and own and cached.owner ~= own.owner then cached.fallback = own end
    job.spot_cache[key] = cached
  end
  return cached or nil
end

-- Where a signal guarding trains entering a rail through one of its ends
-- goes (the end's entry spots), or nil. Cached like spot_for.
local function entry_spot_for(job, info)
  local key = "in:" .. rail_graph.location_key(info.in_loc)
  local cached = job.spot_cache[key]
  if cached == nil then
    local spots = {}
    local function owned(loc)
      return { position = loc.position, direction = loc.direction, rail_layer = loc.rail_layer, owner = info.index,
        waterway = info.waterway }
    end
    if info.usable then spots[1] = owned(info.in_loc) end
    if info.alt_in_loc and info.alt_usable then spots[#spots + 1] = owned(info.alt_in_loc) end
    cached = usable_spot(job, info.location, spots)
    job.spot_cache[key] = cached
  end
  return cached or nil
end

-- Where a selection-edge signal goes when the edge joint cannot take one
-- (a train stop or inserter on every spot): the nearest usable joint along
-- plain track into the selection, walking back from rail `i` where track
-- leaves it (forward = false) or on from rail `i` where it enters. Stops at
-- junctions and forks, and after EDGE_WALK_RAILS rails. Returns the spot
-- and the joint it guards, or nil.
local EDGE_WALK_RAILS = 8
local function inward_edge_spot(job, i, forward)
  local graph, toward, processed, cluster_of = job.graph, job.toward, job.processed, job.cluster_of
  for _ = 1, EDGE_WALK_RAILS do
    local here = graph.ends[i][forward and toward[i] or rail_graph.other_end(toward[i])]
    local nb = #here.neighbours == 1 and here.neighbours[1]
    local j = nb and nb.index
    if not (j and processed[j]) or cluster_of[i] or cluster_of[j]
      or #graph.ends[j][nb.rail_end].neighbours ~= 1
      or (toward[j] == nb.rail_end) == forward then
      return nil
    end
    -- The signal guards trains leaving the upstream rail through this joint.
    local guard = forward and here or graph.ends[j][nb.rail_end]
    local loc = spot_for(job, guard)
    if loc then return loc, guard.location end
    i = j
  end
  return nil
end

-- A junction whose entry or exit joint cannot hold a signal takes in the
-- rail beyond it, so the signal moves to the next usable joint. Junctions
-- that grow into each other share a zone but stay separate blocks: sub_of
-- keeps the junction, cluster_of becomes the zone.
-- grow_pass runs one pass over all rails and returns true when something
-- grew; grow_finish then builds sub_of.
local function grow_pass(ctx, spot_for)
  local graph, cluster_of = ctx.graph, ctx.cluster_of
  local grown = false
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
  return grown
end

local function grow_finish(ctx)
  local graph, cluster_of = ctx.graph, ctx.cluster_of
  local sub_of = {}
  for i, c in pairs(cluster_of) do sub_of[i] = c end
  local alias = {}
  local function root(c)
    while alias[c] do c = alias[c] end
    return c
  end
  for i = 1, #graph.rails do
    local c = cluster_of[i]
    if c then
      for _, nb in ipairs(graph.ends[i][ctx.toward[i]].neighbours) do
        local other = nb.index and cluster_of[nb.index]
        if other and root(other) ~= root(c) then alias[root(other)] = root(c) end
      end
    end
  end
  for i, c in pairs(cluster_of) do cluster_of[i] = root(c) end
  return sub_of
end

-- Rails closer than this (centre lines), away from a joint they share,
-- overlap: the engine puts overlapping and crossing rails in one block.
-- Calibrated on the test save: with every candidate split built, the model
-- matches the engine on all of them for any value from 0.2 to 0.8 (1.2
-- wrongly merged rails 1.0 apart, e.g. a curve running into a merge).
local OVERLAP = 0.5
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

-- Positions where rails i and j join: their ends meet in line. Ends at
-- one spot at an angle are a track crossing right on a joint.
local function shared_joints(graph, i, j)
  local shared = {}
  for _, ei in ipairs(rail_graph.ENDS) do
    for _, ej in ipairs(rail_graph.ENDS) do
      local a, b = graph.ends[i][ei].location, graph.ends[j][ej].location
      local p, q = a.position, b.position
      if math.abs(p.x - q.x) < 0.01 and math.abs(p.y - q.y) < 0.01 and (a.direction - b.direction) % 8 == 0 then
        shared[#shared + 1] = p
      end
    end
  end
  return shared
end

-- True when rails i and j overlap or cross away from joints they share.
local function rails_overlap(graph, shapes, i, j)
  local shared = shared_joints(graph, i, j)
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

-- Overlapping rail pairs (in or next to a junction zone), found once and
-- over several ticks: overlap_setup, then overlap_step until it returns
-- true; the result is ctx.overlaps = { { i, j, crossing }, ... } where
-- crossing means the two share no joint (a real crossing, rather than a
-- fork or merge peeling apart).
local function overlap_setup(ctx)
  local graph, processed = ctx.graph, ctx.processed
  local n = #graph.rails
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
  local keys = {}
  for key in pairs(buckets) do keys[#keys + 1] = key end
  table.sort(keys)
  ctx.ov = { keys = keys, buckets = buckets, shapes = shapes, next = 1, checked = {}, pairs = {} }
end

-- True when the centre lines pass through each other. A curve peeling off
-- a straight runs over the next straight without sharing a joint with it,
-- but stays on one side: that is a fork or merge, not a crossing.
local function shapes_cross(a, b)
  local function cross(o, p, q) return (p.x - o.x) * (q.y - o.y) - (p.y - o.y) * (q.x - o.x) end
  for k = 1, #a - 1 do
    for m = 1, #b - 1 do
      local d1, d2 = cross(a[k], a[k + 1], b[m]), cross(a[k], a[k + 1], b[m + 1])
      local d3, d4 = cross(b[m], b[m + 1], a[k]), cross(b[m], b[m + 1], a[k + 1])
      -- Touching counts (a crossing right on a joint), running in line does not.
      if d1 * d2 <= 0 and d3 * d4 <= 0 and not (d1 == 0 and d2 == 0) then return true end
    end
  end
  return false
end


-- Checks up to `count` grid cells; returns true when every cell is done.
local function overlap_step(ctx, count)
  local graph, ov = ctx.graph, ctx.ov
  local keys, buckets, shapes, checked, pairs_ = ov.keys, ov.buckets, ov.shapes, ov.checked, ov.pairs
  local last = math.min(#keys, ov.next + count - 1)
  for k = ov.next, last do
    local key = keys[k]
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
              if i ~= j and not checked[pair] and layer_i == layer_j then
                checked[pair] = true
                if rails_overlap(graph, shapes, i, j) then
                  pairs_[#pairs_ + 1] = { i, j, #shared_joints(graph, i, j) == 0 and shapes_cross(shapes[i], shapes[j]) }
                end
              end
            end
          end
        end
      end
    end
  end
  ov.next = last + 1
  if ov.next > #keys then
    ctx.overlaps = pairs_
    ctx.ov = nil
    return true
  end
  return false
end

-- The engine's rail blocks once `placements` are built: rails join across
-- a joint unless a signal stands on either one's end there, and overlapping or crossing rails share a
-- block. Returns find(i) -> block root, plus per root: conflict (a fork,
-- merge or crossing is inside) and crossing (a crossing is inside).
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

  -- A signal belongs to the rail end whose spot it stands on, and cuts
  -- that rail from the rails beyond the joint (either direction of travel).
  -- At a merge, a signal on one input leaves the other input joined to the
  -- output: the joint is not cut as a whole.
  local placed = {}
  for _, p in ipairs(placements) do placed[rail_graph.location_key(p)] = true end
  local function guarded(info)
    for _, loc in ipairs(rail_graph.signal_locations(info)) do
      if placed[rail_graph.location_key(loc)] then return true end
    end
    return false
  end
  local branching = {}
  for i = 1, n do
    if processed[i] then
      for _, rail_end in ipairs(rail_graph.ENDS) do
        local info = graph.ends[i][rail_end]
        local cut = guarded(info)
        local count = 0
        for _, nb in ipairs(info.neighbours) do
          if nb.index and processed[nb.index] then
            count = count + 1
            if not (cut or guarded(graph.ends[nb.index][nb.rail_end])) then union(i, nb.index) end
          end
        end
        -- Two rails continue from this end: a fork or merge lies on them.
        if count >= 2 then
          for _, nb in ipairs(info.neighbours) do
            if nb.index and processed[nb.index] then branching[#branching + 1] = nb.index end
          end
        end
      end
    end
  end
  for _, pair in ipairs(ctx.overlaps) do union(pair[1], pair[2]) end
  local conflict, crossing = {}, {}
  for _, i in ipairs(branching) do conflict[find(i)] = true end
  for _, pair in ipairs(ctx.overlaps) do
    local root = find(pair[1])
    conflict[root] = true
    if pair[3] then crossing[root] = true end
  end
  for i in pairs(ctx.stop_rails) do conflict[find(i)] = true end -- a station block always stays
  return find, conflict, crossing
end

-- Inner splits: start from a candidate at every usable joint inside a zone,
-- then prune (rounds until nothing changes):
--  * a split whose sides are one engine block separates nothing;
--  * a plain block (no fork, merge, crossing or station) needs no split at
--    both ends: it joins the block next to it. It joins the block ahead,
--    so the junction behind frees as soon as a train is through and a
--    train waiting further on (say for a station) never stands in it. A
--    crossing ahead is the exception: it is the most contended part, so
--    the block joins the one behind and the split sits right before it.
-- One pruning round; returns the new list and whether anything changed.
local function prune_round(ctx, list)
  do
    local find, conflict, crossing = model_blocks(ctx, list)
    local drop, ins, outs = {}, {}, {}
    for _, p in ipairs(list) do
      if p.role == "internal" then
        local behind, ahead, splits = find(p.sides[1]), nil, false
        for k = 2, #p.sides do
          if find(p.sides[k]) ~= behind then splits = true; ahead = find(p.sides[k]) end
        end
        if not splits then
          drop[p] = true
        else
          p.behind, p.ahead = behind, ahead
          ins[ahead] = ins[ahead] or {}
          table.insert(ins[ahead], p)
          outs[behind] = outs[behind] or {}
          table.insert(outs[behind], p)
        end
      end
    end
    local changed = next(drop) ~= nil
    if not changed then
      local blocks = {}
      for root in pairs(ins) do blocks[#blocks + 1] = root end
      for root in pairs(outs) do if not ins[root] then blocks[#blocks + 1] = root end end
      table.sort(blocks)
      -- Blocks merged this round: a plain block whose neighbours already
      -- changed waits for the next round, when its blocks are known again.
      local touched = {}
      for _, root in ipairs(blocks) do
        if not conflict[root] and not touched[root] then
          local i_list, o_list = ins[root] or {}, outs[root] or {}
          local near_touched = false
          for _, p in ipairs(i_list) do if touched[p.behind] then near_touched = true end end
          for _, p in ipairs(o_list) do if touched[p.ahead] then near_touched = true end end
          if not near_touched then
            local remove
            if #i_list > 0 and #o_list > 0 then
              local keep_in = conflict[i_list[1].behind] and not crossing[o_list[1].ahead]
              remove = keep_in and o_list or i_list
            else
              remove = #i_list > 0 and i_list or o_list
            end
            touched[root] = true
            for _, p in ipairs(remove) do
              drop[p] = true
              changed = true
              touched[p.behind], touched[p.ahead] = true, true
            end
          end
        end
      end
    end
    if not changed then return list, false end
    local kept = {}
    for _, p in ipairs(list) do if not drop[p] then kept[#kept + 1] = p end end
    return kept, true
  end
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
  return { list = {}, keys = {} }
end

-- role: "entry" | "exit" | "stacker_exit" (junction transitions),
-- "internal" (between junctions of one zone), "boundary" (selection edge),
-- "mainline" | "loop" (block splits on plain track).
-- joint: the rail end location the signal guards trains leaving through.
-- sides: rail index and the rail indexes past the joint (internal splits).
local function add_placement(placements, kind, loc, role, joint, sides)
  local key = rail_graph.location_key(loc)
  if placements.keys[key] then return end
  placements.list[#placements.list + 1] = {
    kind = kind,
    position = copy_position(loc.position),
    direction = loc.direction,
    rail_layer = loc.rail_layer,
    role = role,
    joint = { position = copy_position(joint.position), direction = joint.direction },
    sides = sides,
    owner = loc.owner,
    waterway = loc.waterway, -- a buoy (Cargo Ships), not a rail signal
    fallback = loc.fallback,
  }
  placements.keys[key] = placements.list[#placements.list]
end

-- The engine attaches at most one signal per rail and direction: a second
-- one (two signals at both ends of a short rail, facing the same way) is
-- built but guards nothing. Such a pair always involves a spot borrowed
-- from the rail beyond its joint; that one moves back to its own rail's
-- spot, or goes when there is none.
local function one_per_rail(list)
  local function key(owner, direction) return owner and (owner .. "/" .. direction) end
  local taken = {}
  for _, p in ipairs(list) do
    if not p.fallback then
      local k = key(p.owner, p.direction)
      if k then taken[k] = true end
    end
  end
  local kept = {}
  for _, p in ipairs(list) do
    local f = p.fallback
    p.fallback = nil
    if not f then
      kept[#kept + 1] = p
    else
      if taken[key(p.owner, p.direction)] then
        p.position, p.direction, p.rail_layer, p.owner = copy_position(f.position), f.direction, f.rail_layer, f.owner
        p.waterway = f.waterway
      end
      local k = key(p.owner, p.direction)
      if not taken[k] then
        taken[k] = true
        kept[#kept + 1] = p
      end
    end
  end
  return kept
end

-- Two-way track: each connected stretch becomes one block, closed off
-- where it meets one-way track by a pair of signals on the two-way rail
-- at that joint: a chain signal into the stretch (a train enters only when
-- it can get through, so two never meet head-on and none waits inside)
-- and a chain signal out of it (the track either side of a short stretch
-- often overlaps the other direction's track, a junction the cluster
-- search does not see, as the branching rail is the two-way one).
-- Signals inside the stretch are removed. A stretch is left alone (its
-- signals stay, none are added) when any end meets track outside the
-- selection or of unknown direction, or meets one-way and two-way track at
-- once, or cannot take both signals: a lone one-way signal would shut out
-- one direction. Returns the rails of the stretches signalled. (The last
-- signal before a stretch stays a chain signal, see place_mainline: the
-- track just before it can be shared the same way.)
local function place_two_way(job, placements)
  local graph, processed, two_way = job.graph, job.processed, job.two_way
  local seen, handled = {}, {}
  for start = 1, #graph.rails do
    if two_way[start] and not seen[start] then
      local group, stack = {}, { start }
      seen[start] = true
      while #stack > 0 do
        local r = table.remove(stack)
        group[#group + 1] = r
        for _, rail_end in ipairs(rail_graph.ENDS) do
          for _, nb in ipairs(graph.ends[r][rail_end].neighbours) do
            if nb.index and two_way[nb.index] and not seen[nb.index] then
              seen[nb.index] = true
              stack[#stack + 1] = nb.index
            end
          end
        end
      end
      local ends, ok = {}, true
      for _, r in ipairs(group) do
        for _, rail_end in ipairs(rail_graph.ENDS) do
          local info = graph.ends[r][rail_end]
          local one_way, other = 0, 0
          for _, nb in ipairs(info.neighbours) do
            if nb.index and processed[nb.index] then
              one_way = one_way + 1
            elseif not (nb.index and two_way[nb.index]) then
              other = other + 1
            end
          end
          if other > 0 or (one_way > 0 and one_way < #info.neighbours) then
            ok = false
          elseif one_way > 0 then
            local out_loc, in_loc = spot_for(job, info), entry_spot_for(job, info)
            if not (out_loc and in_loc) then ok = false end
            ends[#ends + 1] = { info = info, out_loc = out_loc, in_loc = in_loc }
          end
        end
      end
      if ok and #ends > 0 then
        for _, e in ipairs(ends) do
          add_placement(placements, "chain", e.in_loc, "two_way_entry", e.info.location)
          add_placement(placements, "chain", e.out_loc, "two_way_exit", e.info.location)
        end
        for _, r in ipairs(group) do handled[r] = true end
      end
    end
  end
  return handled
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
    if loc then add_placement(placements, "rail", loc, "loop", info.location) end
  end
  -- Signals at least a train length apart, the first one a train length
  -- after a junction (a train stopped there must clear the junction).
  -- An existing rail signal anywhere a signal may go is kept (extra blocks
  -- on plain track are harmless); new ones only fill gaps of `spacing`,
  -- and not right before a kept one.
  local spacing = L
  local joints = {}
  for k = 1, last_index do
    local d = path.dists[k]
    local r = path.rails[k]
    local info = ctx.graph.ends[r][ctx.toward[r]]
    local loc = spot_for(info)
    local after_junction = path.start_kind == "exit" or path.after_two_way
    local allowed = loc and (not needs_room or path.length - d >= L) and not near_stop(d)
      and (not after_junction or d >= L)
    local kept = false
    if allowed then
      for _, sg in ipairs(rail_graph.signals_at(ctx.signals, loc)) do
        if sg.kind == "rail" and not sg.ghost and not sg.detached then kept = true end
      end
    end
    joints[k] = { d = d, loc = loc, joint = info.location, allowed = allowed, kept = kept }
  end
  local last, chosen, next_kept = 0, {}, nil
  for k = 1, last_index do
    local j = joints[k]
    if next_kept and next_kept <= k then next_kept = nil end
    if not next_kept then
      for m = k + 1, last_index do
        if joints[m].kept then next_kept = m; break end
      end
      next_kept = next_kept or math.huge
    end
    local room = (#chosen == 0 and (path.start_kind == "exit" or path.after_two_way)) and L or spacing
    local soon = next_kept ~= math.huge and joints[next_kept].d - j.d <= spacing / 2
    if j.kept or (j.allowed and j.d - last >= room and not soon) then
      chosen[#chosen + 1] = { loc = j.loc, joint = j.joint }
      last = j.d
    end
  end
  -- Skipped two-way track keeps no signals at its ends, so the block after
  -- the last signal runs into it and trains from both ways share it: a
  -- chain signal lets a train in only when it can get through, else one
  -- waiting inside would shut out the other way.
  local into_skipped = path.into_skipped
  for n, c in ipairs(chosen) do
    if into_skipped and n == #chosen then
      add_placement(placements, "chain", c.loc, "entry", c.joint)
    else
      add_placement(placements, "rail", c.loc, "mainline", c.joint)
    end
  end
  -- No signal of its own: the junction exit before it is that last signal.
  if into_skipped and #chosen == 0 and path.start_kind == "exit" then
    local pred = ctx.graph.ends[path.start][rail_graph.other_end(ctx.toward[path.start])].neighbours[1]
    local loc = spot_for(ctx.graph.ends[pred.index][ctx.toward[pred.index]])
    local exit = loc and placements.keys[rail_graph.location_key(loc)]
    if exit and exit.role == "exit" then exit.kind, exit.role = "chain", "entry" end
  end
end

local function path_rail_entities(ctx, path)
  local rails = {}
  for _, r in ipairs(path.rails) do rails[#rails + 1] = ctx.graph.rails[r] end
  return rails
end

-- Planning runs as a job over several ticks (M.start, then M.step until it
-- returns true, then M.result). All job state is plain data, so a job can
-- live in storage across saves and stays the same for every multiplayer
-- client. M.plan runs a job to the end at once (tests, remote interface).

local GRAPH_RAILS_PER_STEP = 400
local SPOT_RAILS_PER_STEP = 150
local OVERLAP_CELLS_PER_STEP = 15

local STAGES = {}

local COLLECT_STRIP_WIDTH = 32

STAGES[#STAGES + 1] = { name = "collect", run = function(job, surface, force)
  local area = job.area
  job.rails = job.rails or {}
  job.strip_x = job.strip_x or area.left_top.x
  if job.strip_x <= area.right_bottom.x then
    local x1 = job.strip_x + COLLECT_STRIP_WIDTH
    if x1 > area.right_bottom.x then x1 = area.right_bottom.x + 1 end
    for _, rail in ipairs(rail_graph.collect_strip(surface, force, area, job.strip_x, x1)) do
      job.rails[#job.rails + 1] = rail
    end
    job.strip_x = x1
    job.fraction = (job.strip_x - area.left_top.x) / math.max(1, area.right_bottom.x - area.left_top.x + 1)
    return false
  end
  job.rails, job.stops = rail_graph.finish_collect(surface, force, area, job.rails)
  if #job.rails == 0 then
    job.done = true -- nothing selected: M.result returns nil
    return true
  end
  if not job.train_length then
    job.train_length, job.length_info = train_length_mod.detect(surface, force, job.rails, job.stops)
  end
  job.graph = rail_graph.new_graph(job.rails)
  job.cursor = 1
  return true
end }

STAGES[#STAGES + 1] = { name = "graph", run = function(job)
  local last = math.min(#job.rails, job.cursor + GRAPH_RAILS_PER_STEP - 1)
  for i = job.cursor, last do rail_graph.build_ends(job.graph, i) end
  job.cursor = last + 1
  job.fraction = #job.rails > 0 and (job.cursor - 1) / #job.rails or 1
  return job.cursor > #job.rails
end }

STAGES[#STAGES + 1] = { name = "direction", run = function(job, surface, force)
  job.signals = rail_graph.index_signals(surface, force, job.area)
  local toward, status = direction.resolve(job.graph, job.signals, job.stops,
    { surface = surface, force = force, drive_side = job.drive_side })
  job.toward = toward
  job.warnings = {}
  excluded_warnings(job.graph, status, job.warnings)
  job.processed, job.two_way = {}, {}
  for i = 1, #job.rails do
    job.processed[i] = status[i] == "one_way"
    job.two_way[i] = status[i] == "two_way" or nil
  end
  return true
end }

local CROSSING_RAILS_PER_STEP = 400

STAGES[#STAGES + 1] = { name = "junctions", run = function(job)
  if not job.find then
    job.find = clusters.start_find(job.graph, job.processed)
    return false
  end
  if not clusters.find_step(job.graph, job.find, CROSSING_RAILS_PER_STEP) then
    job.fraction = (job.find.next - 1) / math.max(1, #job.rails)
    return false
  end
  job.cluster_of = clusters.finish_find(job.graph, job.find)
  job.find = nil
  job.spot_cache, job.spot_shapes, job.blockers = {}, {}, {}
  job.cursor = 1
  return true
end }

-- Every joint a signal might go at is checked once here, in slices; later
-- stages only read the cache.
STAGES[#STAGES + 1] = { name = "spots", run = function(job)
  local last = math.min(#job.rails, job.cursor + SPOT_RAILS_PER_STEP - 1)
  for i = job.cursor, last do
    if job.processed[i] and #job.graph.ends[i][job.toward[i]].neighbours > 0 then
      spot_for(job, job.graph.ends[i][job.toward[i]])
    end
  end
  job.cursor = last + 1
  job.fraction = #job.rails > 0 and (job.cursor - 1) / #job.rails or 1
  return job.cursor > #job.rails
end }

-- Junction zones: grown past unusable joints, then short gaps merged, one
-- pass per step.
STAGES[#STAGES + 1] = { name = "zones", run = function(job)
  local graph, toward, processed = job.graph, job.toward, job.processed
  if not job.sub_of then
    if grow_pass(job, function(info) return spot_for(job, info) end) then return false end
    job.sub_of = grow_finish(job)
    local stop_rails, plan_stops = {}, {}
    for _, stop in ipairs(job.stops) do
      local i = graph.index_of[stop.connected_rail.unit_number]
      if processed[i] then
        plan_stops[#plan_stops + 1] = stop
        if toward[i] == stop.connected_rail_direction then stop_rails[i] = true end
      end
    end
    job.stop_rails, job.plan_stops = stop_rails, plan_stops
    return false
  end
  job.visited = {}
  local paths = find_paths(job)
  local feeds_station = station_feeding(job, paths)
  job.visited = nil
  if merge_short_gaps(job, paths, feeds_station) then return false end
  job.paths, job.feeds_station = paths, feeds_station
  job.cluster_count = count_clusters(job.cluster_of, #job.rails)
  return true
end }

STAGES[#STAGES + 1] = { name = "placements", run = function(job)
  local graph, toward, processed = job.graph, job.toward, job.processed
  local rails, warnings, train_length = job.rails, job.warnings, job.train_length
  local cluster_of, paths, feeds_station = job.cluster_of, job.paths, job.feeds_station
  local ctx = job
  local function spot(info) return spot_for(job, info) end

  local placements = new_placements()
  -- Junction entries (chain, or rail for stacker exits), exits (rail) and
  -- candidate chain signals at every joint inside a zone (pruned below).
  for i = 1, #rails do
    if processed[i] then
      local info = graph.ends[i][toward[i]]
      if is_interior(info, processed) then
        local splits = cluster_of[i] ~= nil
        for _, nb in ipairs(info.neighbours) do
          if cluster_of[nb.index] ~= cluster_of[i] then splits = false end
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
        local loc = kind and spot(info)
        local sides
        if role == "internal" then
          sides = { i }
          for _, nb in ipairs(info.neighbours) do sides[#sides + 1] = nb.index end
        end
        if loc then add_placement(placements, kind, loc, role, info.location, sides) end
      end
    end
  end

  job.two_way_handled = place_two_way(job, placements)
  for _, w in ipairs(warnings) do
    local first = w.kind == "two_way" and w.rails[1] and graph.index_of[w.rails[1].unit_number]
    if first and job.two_way_handled[first] then w.kind = "two_way_block" end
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
      -- Only toward track outside the selection: skipped two-way track runs
      -- both ways through this joint, and a lone one-way signal there would
      -- shut out one direction (trains never pass a signal from behind).
      local leaves_selection = #info.neighbours > 0
      for _, nb in ipairs(info.neighbours) do
        if nb.index and not processed[nb.index] then leaves_selection = false end
      end
      if leaves_selection and not is_interior(info, processed) then
        local loc, joint = spot(info), info.location
        if not loc then loc, joint = inward_edge_spot(job, i, false) end
        if loc then add_placement(placements, "chain", loc, "boundary", joint) end
      end
      local back = graph.ends[i][rail_graph.other_end(toward[i])]
      for _, nb in ipairs(back.neighbours) do
        if not nb.index then -- skipped track inside the selection keeps its own signals
          local re = nb.rail.get_rail_end(nb.rail_end)
          local outside = { location = re.location, out_loc = re.out_signal_location,
            alt_out_loc = re.alternative_out_signal_location,
            usable = rail_graph.spots_usable(nb.rail),
            alt_usable = rail_graph.alternative_spots_usable(nb.rail),
            waterway = waterways.is_waterway(nb.rail) }
          local loc, joint = spot(outside), re.location
          if not loc and #back.neighbours == 1 then loc = entry_spot_for(job, back) end
          if not loc then loc, joint = inward_edge_spot(job, i, true) end
          if loc then add_placement(placements, cluster_of[i] and "chain" or "rail", loc, "boundary", joint) end
        end
      end
    end
  end

  for _, path in ipairs(paths) do
    place_mainline(ctx, path, placements, spot)
    -- A short exit is only flagged when it is shorter than the grouping
    -- distance (else it is the chosen trade: less waiting, a train may wait
    -- with its tail in the junction behind).
    local short_exit_limit = math.min(train_length, ctx.tuning.zone_gap or settings.global["atm-zone-gap"].value)
    local station = feeds_station[path.end_cluster]
    if path.start_kind == "exit" and path.end_kind == "entry"
        and path.length < (station and train_length or short_exit_limit) then
      warnings[#warnings + 1] = {
        kind = station and "short_stacker_lane" or "short_exit",
        position = copy_position(rails[path.start].position),
        rails = path_rail_entities(ctx, path),
      }
    end
  end

  job.placements = placements
  job.paths, job.feeds_station = nil, nil
  overlap_setup(job)
  return true
end }

STAGES[#STAGES + 1] = { name = "overlaps", run = function(job)
  local done = overlap_step(job, OVERLAP_CELLS_PER_STEP)
  if job.ov then job.fraction = (job.ov.next - 1) / math.max(1, #job.ov.keys) end
  return done
end }

STAGES[#STAGES + 1] = { name = "blocks", run = function(job)
  local list, changed = prune_round(job, job.placements.list)
  job.placements.list = list
  if changed then return false end
  for _, p in ipairs(list) do p.sides, p.behind, p.ahead = nil, nil, nil end
  job.placements.list = one_per_rail(list)
  return true
end }

-- Which of two new signals on one joint slot stays: junction signals
-- first, then selection edges, then block splits on plain track.
local SLOT_PRIORITY = { boundary = 2, mainline = 3, loop = 3 }

STAGES[#STAGES + 1] = { name = "removals", run = function(job, surface, force)
  local rails, processed, area = job.rails, job.processed, job.area
  local placements = job.placements
  -- Every existing signal and signal ghost in the selection goes, unless it
  -- belongs only to skipped (two-way / unknown) track. One that already
  -- matches a placement exactly is left standing instead of being rebuilt.
  local processed_unit = {}
  for i = 1, #rails do
    if processed[i] or job.two_way_handled[i] then processed_unit[rails[i].unit_number] = true end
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
    local attached = e.get_connected_rails()
    -- A Cargo Ships bridge's own signals stay (they belong to the bridge).
    if not waterways.is_bridge_signal(e) and on_processed_track(e, attached) then
      local kind = e.type == "rail-chain-signal" and "chain" or "rail"
      -- A detached signal is never kept: it is removed and built again. Nor
      -- is a rail signal on a waterway, or a buoy on a rail.
      if #attached == 0 then kind = "detached" elseif not waterways.signal_fits(e, attached) then kind = "wrong" end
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
  -- Rails (and the direction) a staying signal already holds: the engine
  -- attaches one signal per rail and direction, so a new one there, on
  -- another spot of that rail, would guard nothing (a selection edge cut
  -- right beside an existing signal).
  local held = {}
  -- Joint slots (see rail_graph.hold_slots) of the signals that stay, those
  -- kept, then new placements by role: a new signal on a taken slot, as where
  -- a selection edge cuts right across the joint from an existing signal,
  -- would be built but attached to nothing.
  local taken = rail_graph.new_slot_set()
  local function slots_of(p)
    local near = surface.find_entities_filtered { position = p.position, radius = 4, type = rail_graph.RAIL_TYPES }
    return rail_graph.signal_slots(near, p)
  end
  for _, list in pairs(job.signals.by_key) do
    for _, sg in ipairs(list) do
      local e = sg.entity
      if not sg.ghost and e.valid and not is_candidate[e.unit_number] then
        for _, r in ipairs(e.get_connected_rails()) do
          local i = job.graph.index_of[r.unit_number]
          if i then held[i .. "/" .. e.direction] = true end
        end
        local loc = { position = e.position, direction = e.direction, rail_layer = e.rail_layer }
        rail_graph.hold_slots(taken, rail_graph.signal_slots(e.get_connected_rails(), loc), e.direction)
      end
    end
  end
  local kept_candidate, new_placements, kept_placements = {}, {}, {}
  for _, p in ipairs(placements.list) do
    local n = candidate_by_key[p.kind .. "|" .. rail_graph.location_key(p)]
    -- A signal that stays (outside the selection, or on skipped track) on
    -- the spot: leave it alone and place nothing there.
    local staying
    for _, sg in ipairs(rail_graph.signals_at(job.signals, p)) do
      if not is_candidate[sg.entity.unit_number] then staying = sg end
    end
    if staying then
      if staying.kind == p.kind then kept_placements[#kept_placements + 1] = p end
    elseif n and not kept_candidate[n] then
      kept_candidate[n] = true
      kept_placements[#kept_placements + 1] = p
      rail_graph.hold_slots(taken, slots_of(p), p.direction)
    elseif not (p.owner and held[p.owner .. "/" .. p.direction]) then
      new_placements[#new_placements + 1] = p
    end
  end
  local order = {}
  for i = 1, #new_placements do order[i] = i end
  table.sort(order, function(a, b)
    local ra, rb = SLOT_PRIORITY[new_placements[a].role] or 1, SLOT_PRIORITY[new_placements[b].role] or 1
    if ra ~= rb then return ra < rb end
    return a < b
  end)
  local accepted = {}
  for _, i in ipairs(order) do
    local p = new_placements[i]
    local slots = slots_of(p)
    if not rail_graph.slots_taken(taken, slots, p.direction) then
      accepted[i] = true
      rail_graph.hold_slots(taken, slots, p.direction)
    end
  end
  -- Spots taken by entities the player lets us demolish: one conflict per
  -- placement there, and every such entity once in demolitions.
  local final_placements, conflicts, demolitions = {}, {}, {}
  for i, p in ipairs(new_placements) do
    if accepted[i] then
      final_placements[#final_placements + 1] = p
      local blockers = job.blockers[rail_graph.location_key(p)]
      if blockers then
        conflicts[#conflicts + 1] = { key = rail_graph.location_key(p), position = copy_position(p.position), blockers = blockers }
        for _, e in ipairs(blockers) do
          local seen = false
          for _, d in ipairs(demolitions) do seen = seen or d == e end
          if not seen then demolitions[#demolitions + 1] = e end
        end
      end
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

  job.result = {
    surface_index = job.surface_index,
    force_name = job.force_name,
    area = area,
    train_length = job.train_length,
    length_info = job.length_info, -- { source, carriages } when detected here
    rails = plan_rails,
    stops = job.plan_stops,
    removals = removals,
    placements = final_placements,
    conflicts = conflicts, -- { key, position, blockers = { LuaEntity, ... } }
    demolitions = demolitions, -- entities to remove so conflict placements can be built
    warnings = job.warnings,
    kept_placements = kept_placements, -- existing signals that already match
    stats = { rails = #plan_rails, clusters = job.cluster_count, kept = #kept_placements },
  }
  return true
end }

M.STAGE_COUNT = #STAGES

function M.start(surface, force, area, opts)
  return {
    surface_index = surface.index,
    force_name = force.name,
    area = rail_graph.normalize_area(area),
    -- nil: detected from the trains on or scheduled to the selected rails.
    train_length = opts and opts.train_length,
    -- Test knobs: zone_gap (tiles), instead of the atm-zone-gap setting.
    tuning = (opts and opts.tuning) or {},
    drive_side = (opts and opts.drive_side) or settings.global["atm-drive-side"].value,
    -- Where every spot of a joint is taken: true demolishes what stands on
    -- one, a set of location keys only on those spots; nil moves the signal.
    demolish = opts and opts.demolish,
    stage = 1,
    fraction = 0,
  }
end

-- Runs one slice of work. Returns true when the plan is ready (M.result).
-- Errors (a surface or force gone) propagate to the caller.
function M.step(job)
  if job.done then return true end
  job.tuning = job.tuning or {} -- jobs saved by an older version
  job.two_way = job.two_way or {}
  job.blockers = job.blockers or {}
  local stage = STAGES[job.stage]
  if not stage then return true end
  local surface, force = game.get_surface(job.surface_index), game.forces[job.force_name]
  assert(surface and force, "plan surface or force no longer exists")
  if stage.run(job, surface, force) then
    job.stage = job.stage + 1
    job.fraction = 0
  end
  return job.done or job.stage > #STAGES
end

-- Overall progress 0..1 and the current stage name (for the locale key
-- atm.stage-<name>).
function M.progress(job)
  local stage = STAGES[job.stage]
  return math.min(1, (job.stage - 1 + (job.fraction or 0)) / #STAGES), stage and stage.name or "done"
end

function M.result(job)
  return job.result
end

function M.plan(surface, force, area, opts)
  local job = M.start(surface, force, area, opts)
  while not M.step(job) do end
  return M.result(job)
end

return M
