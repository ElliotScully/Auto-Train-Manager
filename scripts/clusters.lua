-- Junction detection: groups forks, merges and crossings into clusters.
local rail_graph = require("scripts.rail_graph")

local M = {}

local BUCKET = 4 -- tiles per grid cell for the crossing search
local EPS = 1e-6

local function orient(a, b, c)
  return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
end

-- True when segments ab and cd cross at a single interior point.
local function proper_intersection(a, b, c, d)
  local o1, o2 = orient(a, b, c), orient(a, b, d)
  local o3, o4 = orient(c, d, a), orient(c, d, b)
  return ((o1 > EPS and o2 < -EPS) or (o1 < -EPS and o2 > EPS))
    and ((o3 > EPS and o4 < -EPS) or (o3 < -EPS and o4 > EPS))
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

local function connected(graph, i, j)
  for _, rail_end in ipairs(rail_graph.ENDS) do
    for _, nb in ipairs(graph.ends[i][rail_end].neighbours) do
      if nb.index == j then return true end
    end
  end
  return false
end

-- Calls fn(i, j) for every pair of processed, non-connected rails on the same
-- layer whose end-to-end chords cross. Pairs are visited in sorted order.
local function each_crossing(graph, processed, fn)
  local FRONT, BACK = defines.rail_direction.front, defines.rail_direction.back
  local buckets, chords = {}, {}
  for i = 1, #graph.rails do
    local a, b = graph.ends[i][FRONT].location, graph.ends[i][BACK].location
    if processed[i] and a.rail_layer == b.rail_layer then
      chords[i] = { a.position, b.position, a.rail_layer }
      local x0 = math.floor(math.min(a.position.x, b.position.x) / BUCKET)
      local x1 = math.floor(math.max(a.position.x, b.position.x) / BUCKET)
      local y0 = math.floor(math.min(a.position.y, b.position.y) / BUCKET)
      local y1 = math.floor(math.max(a.position.y, b.position.y) / BUCKET)
      for bx = x0, x1 do
        for by = y0, y1 do
          local key = bx .. "," .. by
          local list = buckets[key]
          if not list then list = {}; buckets[key] = list end
          list[#list + 1] = i
        end
      end
    end
  end

  local seen = {}
  for i = 1, #graph.rails do
    local ci = chords[i]
    if ci then
      local x0 = math.floor(math.min(ci[1].x, ci[2].x) / BUCKET)
      local x1 = math.floor(math.max(ci[1].x, ci[2].x) / BUCKET)
      local y0 = math.floor(math.min(ci[1].y, ci[2].y) / BUCKET)
      local y1 = math.floor(math.max(ci[1].y, ci[2].y) / BUCKET)
      for bx = x0, x1 do
        for by = y0, y1 do
          for _, j in ipairs(buckets[bx .. "," .. by]) do
            local pair = i * (#graph.rails + 1) + j
            if j > i and not seen[pair] then
              seen[pair] = true
              local cj = chords[j]
              if ci[3] == cj[3] and not connected(graph, i, j)
                and proper_intersection(ci[1], ci[2], cj[1], cj[2]) then
                fn(i, j)
              end
            end
          end
        end
      end
    end
  end
end

-- Returns cluster_of[i] (cluster id or nil) and the number of clusters.
-- Only rails with processed[i] == true take part.
function M.find(graph, processed)
  local n = #graph.rails
  local is_cluster = {}
  local uf = new_union_find(n)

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

  each_crossing(graph, processed, function(i, j)
    is_cluster[i] = true
    is_cluster[j] = true
    uf.union(i, j)
  end)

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

return M
