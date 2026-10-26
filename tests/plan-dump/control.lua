-- Plans the whole nauvis rail network of a loaded save and writes the rails,
-- planned placements, surviving existing signals and warnings as JSON to
-- script-output/atm-dump.json (plotted by tests/plot_dump.py).
local planner = require("__auto-train-manager__.scripts.planner")
local rail_graph = require("__auto-train-manager__.scripts.rail_graph")
local train_length = require("__auto-train-manager__.scripts.train_length")

local FRONT, BACK = defines.rail_direction.front, defines.rail_direction.back

local function loc_json(loc)
  return string.format('{"x":%.3f,"y":%.3f,"d":%d,"l":%d}', loc.position.x, loc.position.y, loc.direction, loc.rail_layer)
end

local function signal_json(kind, role, position, direction, joint)
  local j = joint and string.format(',"jx":%.3f,"jy":%.3f,"jd":%d', joint.position.x, joint.position.y, joint.direction) or ""
  return string.format('{"k":"%s","r":"%s","x":%.3f,"y":%.3f,"d":%d%s}', kind, role, position.x, position.y, direction, j)
end

local function dump(surface, force, plan)
  local rails = {}
  for _, r in ipairs(surface.find_entities_filtered{ area = plan.area, type = rail_graph.RAIL_TYPES, force = force }) do
    rails[#rails + 1] = string.format('{"t":"%s","x":%.2f,"y":%.2f,"a":%s,"b":%s}', r.type, r.position.x, r.position.y,
      loc_json(r.get_rail_end(FRONT).location), loc_json(r.get_rail_end(BACK).location))
  end
  local signals = {}
  for _, p in ipairs(plan.placements) do
    signals[#signals + 1] = signal_json(p.kind, p.role or "", p.position, p.direction, p.joint)
  end
  -- Existing signals the plan keeps because they already match a placement.
  local kept = {}
  for _, p in ipairs(plan.kept_placements) do
    signals[#signals + 1] = signal_json(p.kind, p.role .. "=", p.position, p.direction, p.joint)
    kept[string.format("%g,%g", p.position.x, p.position.y)] = true
  end
  -- Other existing signals that stay (at selection edges).
  local removed = {}
  for _, e in ipairs(plan.removals) do removed[e.unit_number] = true end
  for _, e in ipairs(surface.find_entities_filtered{ area = plan.area, type = rail_graph.SIGNAL_TYPES, force = force }) do
    if not removed[e.unit_number] and not kept[string.format("%g,%g", e.position.x, e.position.y)] then
      signals[#signals + 1] = signal_json(e.type == "rail-chain-signal" and "chain" or "rail", "kept", e.position, e.direction)
    end
  end
  local warnings = {}
  for _, w in ipairs(plan.warnings) do
    warnings[#warnings + 1] = string.format('{"k":"%s","x":%.2f,"y":%.2f}', w.kind, w.position.x, w.position.y)
  end
  helpers.write_file("atm-dump.json", '{"rails":[' .. table.concat(rails, ",") .. '],"placements":['
    .. table.concat(signals, ",") .. '],"warnings":[' .. table.concat(warnings, ",") .. "]}", false)
end

script.on_event(defines.events.on_tick, function()
  if storage.done then return end
  storage.done = true
  local surface, force = game.surfaces.nauvis, game.forces.player
  local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
  for _, e in ipairs(surface.find_entities_filtered{ type = rail_graph.RAIL_TYPES, force = force }) do
    x0, y0 = math.min(x0, e.position.x), math.min(y0, e.position.y)
    x1, y1 = math.max(x1, e.position.x), math.max(y1, e.position.y)
  end
  local area = { left_top = { x = x0 - 1, y = y0 - 1 }, right_bottom = { x = x1 + 1, y = y1 + 1 } }
  local rails, stops = planner.collect(surface, force, area)
  local plan = planner.plan(surface, force, area, { train_length = train_length.detect(surface, force, rails, stops) })
  dump(surface, force, plan)
  print("ATM-DUMP DONE " .. #plan.placements)
end)
