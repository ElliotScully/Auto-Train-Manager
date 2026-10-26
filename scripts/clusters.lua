-- Junction detection: groups forks, merges and crossings into clusters.
local rail_graph = require("scripts.rail_graph")

local M = {}

local BUCKET = 4 -- tiles per grid cell for the crossing search
local EPS = 1e-6
local SAMPLES = 8 -- line pieces per curved rail

local function orient(a, b, c)
  return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
end

local function sign(v)
  if v > EPS then return 1 elseif v < -EPS then return -1 end
  return 0
end

-- True when segments ab and cd cross or touch (an end lying on the other
-- segment counts: curves often cross a straight exactly at its joint).
-- Collinear pieces do not count; parallel track is not a crossing.
local function segments_meet(a, b, c, d)
  local o1, o2 = sign(orient(a, b, c)), sign(orient(a, b, d))
  local o3, o4 = sign(orient(c, d, a)), sign(orient(c, d, b))
  if o1 == 0 and o2 == 0 then return false end
  return o1 * o2 <= 0 and o3 * o4 <= 0
end

-- Unit vector of a defines.direction (16 directions, 0 = north, y down).
local function unit(dir)
  local angle = dir * math.pi / 8
  return math.sin(angle), -math.cos(angle)
end

-- Polyline along the rail. End location directions point out of the rail,
-- so a curve is the quadratic Bezier whose control point is where the two
-- end tangents meet (within a few hundredths of a tile of the real arc).
function M.rail_shape(a, b)
  local ux, uy = unit(a.direction)
  local vx, vy = unit(b.direction)
  local det = ux * vy - uy * vx
  local pa, pb = a.position, b.position
  if math.abs(det) < EPS then return { pa, pb } end
  local s = ((pb.x - pa.x) * vy - (pb.y - pa.y) * vx) / det
  local cx, cy = pa.x + s * ux, pa.y + s * uy
  local points = {}
  for k = 0, SAMPLES do
    local t = k / SAMPLES
    local u = 1 - t
    points[#points + 1] = {
      x = u * u * pa.x + 2 * u * t * cx + t * t * pb.x,
      y = u * u * pa.y + 2 * u * t * cy + t * t * pb.y,
    }
  end
  return points
end

local function shapes_meet(p, q)
  for k = 1, #p - 1 do
    for m = 1, #q - 1 do
      if segments_meet(p[k], p[k + 1], q[m], q[m + 1]) then return true end
    end
  end
  return false
end

local function same_point(a, b)
  return math.abs(a.x - b.x) < 0.01 and math.abs(a.y - b.y) < 0.01
end

-- Rails meeting at a common joint (connected, or fork/merge partners) touch
-- there without crossing.
local function share_joint(graph, i, j)
  local FRONT, BACK = defines.rail_direction.front, defines.rail_direction.back
  for _, ei in ipairs({ FRONT, BACK }) do
    for _, ej in ipairs({ FRONT, BACK }) do
      if same_point(graph.ends[i][ei].location.position, graph.ends[j][ej].location.position) then return true end
    end
  end
  return false
end

local function new_union_find(n)
  local parent = {}
  for i = 1, n do parent[i] = i end
  local uf = {}
  function uf.find(i)
    while parent[i] ~= i do
      parent[i] = parent[parent[i]]
      i = parent[i]
    end
    return i
  end
  function uf.union(a, b)
    local ra, rb = uf.find(a), uf.find(b)
    if ra < rb then parent[rb] = ra elseif rb < ra then parent[ra] = rb end
  end
  return uf
end

-- Calls fn(i, j) for every pair of processed rails on the same layer that
-- cross without sharing a joint. Pairs are visited in sorted order.
-- Junction detection, resumable so it can be spread over ticks:
-- M.start_find(graph, processed) -> state; M.find_step(graph, state, count)
-- until it returns true; then M.finish_find(graph, state) -> cluster_of, n.
-- State is plain data.
function M.start_find(graph, processed)
  local FRONT, BACK = defines.rail_direction.front, defines.rail_direction.back
  local n = #graph.rails
  local is_cluster = {}
  for i = 1, n do
    if processed[i] then
      for _, rail_end in ipairs(rail_graph.ENDS) do
        local nbs = graph.ends[i][rail_end].neighbours
        if #nbs >= 2 then
          is_cluster[i] = true
          for _, nb in ipairs(nbs) do
            if nb.index and processed[nb.index] then is_cluster[nb.index] = true end
          end
        end
      end
    end
  end

  local buckets, shapes, boxes = {}, {}, {}
  for i = 1, n do
    local a, b = graph.ends[i][FRONT].location, graph.ends[i][BACK].location
    if processed[i] and a.rail_layer == b.rail_layer then
      local shape = M.rail_shape(a, b)
      local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
      for _, p in ipairs(shape) do
        x0, y0 = math.min(x0, p.x), math.min(y0, p.y)
        x1, y1 = math.max(x1, p.x), math.max(y1, p.y)
      end
      shapes[i] = shape
      boxes[i] = {
        math.floor(x0 / BUCKET), math.floor(y0 / BUCKET),
        math.floor(x1 / BUCKET), math.floor(y1 / BUCKET), a.rail_layer,
      }
      for bx = boxes[i][1], boxes[i][3] do
        for by = boxes[i][2], boxes[i][4] do
          local key = bx .. "," .. by
          local list = buckets[key]
          if not list then list = {}; buckets[key] = list end
          list[#list + 1] = i
        end
      end
    end
  end
  return { is_cluster = is_cluster, buckets = buckets, shapes = shapes, boxes = boxes,
    seen = {}, crossings = {}, next = 1 }
end

-- Finds crossings (rails on one layer that cross without sharing a joint)
-- for up to `count` rails; returns true when all rails are done.
function M.find_step(graph, state, count)
  local n = #graph.rails
  local buckets, shapes, boxes, seen = state.buckets, state.shapes, state.boxes, state.seen
  local last = math.min(n, state.next + count - 1)
  for i = state.next, last do
    local box = boxes[i]
    if box then
      for bx = box[1], box[3] do
        for by = box[2], box[4] do
          for _, j in ipairs(buckets[bx .. "," .. by]) do
            local pair = i * (n + 1) + j
            if j > i and not seen[pair] then
              seen[pair] = true
              if box[5] == boxes[j][5] and not share_joint(graph, i, j)
                and shapes_meet(shapes[i], shapes[j]) then
                state.crossings[#state.crossings + 1] = { i, j }
              end
            end
          end
        end
      end
    end
  end
  state.next = last + 1
  return state.next > n
end

-- Returns cluster_of[i] (cluster id or nil) and the number of clusters.
function M.finish_find(graph, state)
  local n = #graph.rails
  local is_cluster = state.is_cluster
  local uf = new_union_find(n)
  for _, pair in ipairs(state.crossings) do
    is_cluster[pair[1]] = true
    is_cluster[pair[2]] = true
    uf.union(pair[1], pair[2])
  end
  for i = 1, n do
    if is_cluster[i] then
      for _, rail_end in ipairs(rail_graph.ENDS) do
        for _, nb in ipairs(graph.ends[i][rail_end].neighbours) do
          if nb.index and is_cluster[nb.index] then uf.union(i, nb.index) end
        end
      end
    end
  end

  local cluster_of, id_of_root, count = {}, {}, 0
  for i = 1, n do
    if is_cluster[i] then
      local root = uf.find(i)
      if not id_of_root[root] then
        count = count + 1
        id_of_root[root] = count
      end
      cluster_of[i] = id_of_root[root]
    end
  end
  return cluster_of, count
end

-- Returns cluster_of[i] (cluster id or nil) and the number of clusters.
-- Only rails with processed[i] == true take part.
function M.find(graph, processed)
  local state = M.start_find(graph, processed)
  while not M.find_step(graph, state, #graph.rails) do end
  return M.finish_find(graph, state)
end

return M
