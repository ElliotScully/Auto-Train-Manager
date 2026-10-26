-- Plans every rail network of a loaded save, builds it instantly and takes
-- in-game screenshots of each junction zone before and after, plus one with
-- each signal's role, guarded joint and travel direction drawn on top.
-- Used by tests/screenshot.sh in a graphical run on a save copy.
local planner = require("__auto-train-manager__.scripts.planner")
local executor = require("__auto-train-manager__.scripts.executor")
local rail_graph = require("__auto-train-manager__.scripts.rail_graph")
local train_length = require("__auto-train-manager__.scripts.train_length")

local DIR = "atm-shots/"
local LINK = 12 -- placements this close belong to one zone
local MARGIN = 8
local MAX_PIXELS = 1600
local ROLE_COLOURS = {
  entry = { 0.2, 0.4, 1 }, internal = { 0.6, 0.2, 1 }, exit = { 0.1, 0.9, 0.2 },
  stacker_exit = { 1, 0.8, 0 }, mainline = { 0.7, 0.7, 0.7 }, loop = { 0.7, 0.7, 0.7 },
}

local state = { step = 0 }

local function bbox(points, pad)
  local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
  for _, p in ipairs(points) do
    x0, y0 = math.min(x0, p.x), math.min(y0, p.y)
    x1, y1 = math.max(x1, p.x), math.max(y1, p.y)
  end
  return { left_top = { x = x0 - pad, y = y0 - pad }, right_bottom = { x = x1 + pad, y = y1 + pad } }
end

-- Single-linkage groups of junction placements.
local function zones(placements, kept)
  local points = {}
  for _, list in ipairs({ placements, kept }) do
    for _, pl in ipairs(list) do
      if pl.role ~= "mainline" and pl.role ~= "loop" then points[#points + 1] = pl.position end
    end
  end
  local zone_of, result = {}, {}
  for i = 1, #points do
    if not zone_of[i] then
      local zone, stack = { points[i] }, { i }
      zone_of[i] = true
      while #stack > 0 do
        local a = points[table.remove(stack)]
        for j = 1, #points do
          local b = points[j]
          if not zone_of[j] and (a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 <= LINK * LINK then
            zone_of[j] = true
            zone[#zone + 1] = b
            stack[#stack + 1] = j
          end
        end
      end
      result[#result + 1] = bbox(zone, MARGIN)
    end
  end
  table.sort(result, function(a, b)
    return a.left_top.x + a.left_top.y < b.left_top.x + b.left_top.y
  end)
  return result
end

local function shoot(surface, zone, name)
  local w = zone.right_bottom.x - zone.left_top.x
  local h = zone.right_bottom.y - zone.left_top.y
  local zoom = math.min(1, MAX_PIXELS / (32 * math.max(w, h)))
  game.take_screenshot {
    surface = surface,
    position = { (zone.left_top.x + zone.right_bottom.x) / 2, (zone.left_top.y + zone.right_bottom.y) / 2 },
    resolution = { math.ceil(w * 32 * zoom), math.ceil(h * 32 * zoom) },
    zoom = zoom, path = DIR .. name, show_entity_info = true, hide_clouds = true, hide_fog = true,
    daytime = 0, force_render = true,
  }
end

local steps = {}

steps[1] = function()
  local surface = game.surfaces.nauvis
  local force = game.forces.player
  local positions = {}
  for _, rail in ipairs(surface.find_entities_filtered { type = rail_graph.RAIL_TYPES, force = force }) do
    positions[#positions + 1] = rail.position
  end
  local area = bbox(positions, 1)
  local rails, stops = planner.collect(surface, force, area)
  local plan = planner.plan(surface, force, area, { train_length = train_length.detect(surface, force, rails, stops) })
  state.surface, state.force, state.plan, state.zones = surface, force, plan, zones(plan.placements, plan.kept_placements)
  local lines = {}
  for k, z in ipairs(state.zones) do
    lines[#lines + 1] = string.format("zone %d centre %.1f,%.1f", k,
      (z.left_top.x + z.right_bottom.x) / 2, (z.left_top.y + z.right_bottom.y) / 2)
    shoot(surface, z, string.format("zone%02d-before.png", k))
  end
  helpers.write_file(DIR .. "zones.txt", table.concat(lines, "\n") .. "\n")
  state.before = {}
  for _, e in ipairs(surface.find_entities_filtered { type = rail_graph.SIGNAL_TYPES, force = force }) do
    state.before[e.unit_number] = true
  end
end

steps[2] = function()
  executor.execute(nil, state.plan, { instant = true })
end

steps[3] = function()
  for k, z in ipairs(state.zones) do shoot(state.surface, z, string.format("zone%02d-after.png", k)) end
end

-- Overlay: each planned signal (new or kept as-is) gets a line to the joint
-- it guards and an arrow there showing the travel direction it controls,
-- coloured by role. Signals the plan left alone (edges) are labelled EDGE.
local LABELS = { entry = "IN", internal = "I", exit = "OUT", stacker_exit = "S", mainline = "M", loop = "L" }

local function unit(direction)
  local angle = direction * math.pi / 8
  return math.sin(angle), -math.cos(angle)
end

local function draw_placement(pl, kept)
  local surface = state.surface
  local colour = ROLE_COLOURS[pl.role] or { 1, 0, 0 }
  local j = pl.joint.position
  rendering.draw_line { surface = surface, from = pl.position, to = j, color = colour, width = 2 }
  local ux, uy = unit(pl.joint.direction)
  local tip = { x = j.x + 1.6 * ux, y = j.y + 1.6 * uy }
  rendering.draw_line { surface = surface, from = j, to = tip, color = colour, width = 4 }
  for _, side in ipairs({ 1, -1 }) do
    rendering.draw_line { surface = surface, from = tip, color = colour, width = 4,
      to = { x = tip.x - 0.6 * ux + side * 0.45 * uy, y = tip.y - 0.6 * uy - side * 0.45 * ux } }
  end
  rendering.draw_text { surface = surface, target = pl.position, text = LABELS[pl.role] .. (kept and "=" or ""),
    color = colour, scale = 1.4, target_offset = { 0.4, -0.7 } }
end

steps[4] = function()
  local planned = {}
  for _, pl in ipairs(state.plan.placements) do
    draw_placement(pl, false)
    planned[string.format("%g,%g", pl.position.x, pl.position.y)] = true
  end
  for _, pl in ipairs(state.plan.kept_placements) do
    draw_placement(pl, true)
    planned[string.format("%g,%g", pl.position.x, pl.position.y)] = true
  end
  for _, e in ipairs(state.surface.find_entities_filtered { type = rail_graph.SIGNAL_TYPES, force = state.force }) do
    if not planned[string.format("%g,%g", e.position.x, e.position.y)] then
      rendering.draw_text { surface = state.surface, target = e, text = "EDGE", color = { 1, 1, 1 },
        scale = 1.2, target_offset = { 0.4, -0.7 } }
    end
  end
end

steps[5] = function()
  for k, z in ipairs(state.zones) do shoot(state.surface, z, string.format("zone%02d-links.png", k)) end
end

steps[30] = function()
  helpers.write_file(DIR .. "done.txt", "done\n")
end

script.on_event(defines.events.on_tick, function()
  state.step = state.step + 1
  local step = steps[state.step]
  if step then step() end
end)
