-- Plans every rail network of a loaded save and prints a summary.
-- Lines are prefixed "ATM-CHECK" for tests/save_check.sh.
local planner = require("__auto-train-manager__.scripts.planner")
local rail_graph = require("__auto-train-manager__.scripts.rail_graph")
local train_length = require("__auto-train-manager__.scripts.train_length")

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

local function check_surface(surface, force)
  local all = surface.find_entities_filtered{ type = rail_graph.RAIL_TYPES, force = force }
  if #all == 0 then return end
  local area = bbox(all)
  local rails, stops = planner.collect(surface, force, area)
  local length = train_length.detect(surface, force, rails, stops)
  local plan = planner.plan(surface, force, area, { train_length = length })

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
  spot_check(surface, force, plan.placements)
end

script.on_event(defines.events.on_tick, function()
  if storage.atm_check_done then return end
  storage.atm_check_done = true
  local surfaces = {}
  for _, surface in pairs(game.surfaces) do surfaces[#surfaces + 1] = surface end
  table.sort(surfaces, function(a, b) return a.index < b.index end)
  for _, surface in ipairs(surfaces) do
    for _, force in pairs(game.forces) do check_surface(surface, force) end
  end
  out("DONE")
end)
