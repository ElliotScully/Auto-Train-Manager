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

-- Two straight rails: the tiniest gap between two junction pieces.
local CLUMP_DISTANCE = 4
local EXPECTED_KIND = { entry = "chain", exit = "rail", stacker_exit = "rail", mainline = "rail", loop = "rail" }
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
  local INTO = { entry = true, stacker_exit = true }
  if (INTO[a.role] and b.role == "exit" and ahead > 0)
    or (a.role == "exit" and INTO[b.role] and ahead < 0) then
    return false
  end
  return true
end

-- Invariants of the layout after the plan is applied: placement kinds match
-- their roles (chain in, rail out) and no clumps. Returns the violation count.
local function check_invariants(surface, force, plan)
  local violations = 0
  local signals = {}
  for _, pl in ipairs(plan.placements) do
    signals[#signals + 1] = { kind = pl.kind, role = pl.role, position = pl.position, direction = pl.direction }
    if EXPECTED_KIND[pl.role] ~= pl.kind then
      violations = violations + 1
      out("violation kind", pl.kind, "for role", tostring(pl.role), "at", fmt(pl.position))
    end
  end
  local removed = {}
  for _, e in ipairs(plan.removals) do removed[e.unit_number] = true end
  for _, e in ipairs(surface.find_entities_filtered{ area = plan.area, type = rail_graph.SIGNAL_TYPES, force = force }) do
    if not removed[e.unit_number] then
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
  out("invariant_violations", check_invariants(surface, force, plan))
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
