-- Per-player preview of a plan: rendering objects plus a small confirm/cancel GUI.
local M = {}

local FRAME = "atm-preview-frame"

local COLORS = {
  rail = { 0.2, 0.9, 0.2 },
  chain = { 0.2, 0.5, 1.0 },
  removal = { 1.0, 0.15, 0.15 },
  warning = { 1.0, 0.6, 0.1 },
  two_way = { 0.6, 0.6, 0.6 },
  two_way_block = { 0.4, 0.7, 1 },
  unknown_direction = { 0.7, 0.3, 0.9 },
}

local function render_list(player)
  storage.atm_renders = storage.atm_renders or {}
  local list = storage.atm_renders[player.index]
  if not list then
    list = {}
    storage.atm_renders[player.index] = list
  end
  return list
end

-- Unit vector for a 16-way defines.direction (0 = north, clockwise; map y grows south).
local function direction_vector(direction)
  local angle = direction * math.pi / 8
  return math.sin(angle), -math.cos(angle)
end

local function draw_placement(draw, placement)
  local color = COLORS[placement.kind] or COLORS.rail
  local pos = placement.position
  draw("draw_circle", { color = color, radius = 0.5, width = 3, target = pos })
  local dx, dy = direction_vector(placement.direction)
  draw("draw_line", {
    color = color, width = 3,
    from = pos, to = { x = pos.x + dx * 0.8, y = pos.y + dy * 0.8 },
  })
end

local function draw_removal(draw, entity)
  if not entity.valid then return end
  local p = entity.position
  local color = COLORS.removal
  draw("draw_line", { color = color, width = 3, from = { p.x - 0.4, p.y - 0.4 }, to = { p.x + 0.4, p.y + 0.4 } })
  draw("draw_line", { color = color, width = 3, from = { p.x - 0.4, p.y + 0.4 }, to = { p.x + 0.4, p.y - 0.4 } })
end

-- Huge selections can produce thousands of skipped rails; drawing stops at
-- these budgets and the GUI says so.
local MAX_RAIL_LINES = 4000
local MAX_WARNING_TEXTS = 200

local function draw_rail_line(draw, rail, color)
  if not rail.valid then return end
  local a = rail.get_rail_end(defines.rail_direction.front).location.position
  local b = rail.get_rail_end(defines.rail_direction.back).location.position
  draw("draw_line", { color = color, width = 4, from = a, to = b })
end

-- Returns true when something was left out because of the budgets.
local function draw_warnings(draw, warnings)
  local lines, texts, truncated = 0, 0, false
  for _, warning in ipairs(warnings) do
    local color = COLORS[warning.kind] or COLORS.warning
    for _, rail in ipairs(warning.rails or {}) do
      if lines >= MAX_RAIL_LINES then truncated = true break end
      draw_rail_line(draw, rail, color)
      lines = lines + 1
    end
    if texts >= MAX_WARNING_TEXTS then
      truncated = true
    else
      texts = texts + 1
      draw("draw_text", {
        text = { "atm.warning-" .. warning.kind },
        color = COLORS.warning,
        target = warning.position,
        scale = 1.2,
        alignment = "center",
        vertical_alignment = "middle",
      })
    end
  end
  return truncated
end

local WARNING_KINDS = { "two_way", "two_way_block", "unknown_direction", "short_exit", "short_stacker_lane", "place_failed" }

local function warning_counts(warnings)
  local counts = {}
  for _, warning in ipairs(warnings) do
    counts[warning.kind] = (counts[warning.kind] or 0) + 1
  end
  return counts
end

local function count_kinds(placements)
  local rail, chain = 0, 0
  for _, placement in ipairs(placements) do
    if placement.kind == "chain" then chain = chain + 1 else rail = rail + 1 end
  end
  return rail, chain
end

local function open_gui(player, plan, length_info, truncated)
  local frame = player.gui.screen.add({ type = "frame", name = FRAME, direction = "vertical", caption = { "atm.preview-title" } })
  local rail, chain = count_kinds(plan.placements)
  frame.add({ type = "label", caption = { "atm.placements-rail", rail } })
  frame.add({ type = "label", caption = { "atm.placements-chain", chain } })
  frame.add({ type = "label", caption = { "atm.removals", #plan.removals } })
  frame.add({ type = "label", caption = { "atm.kept", plan.stats and plan.stats.kept or 0 } })
  frame.add({ type = "label", caption = { "atm.warnings", #plan.warnings } })
  local counts = warning_counts(plan.warnings)
  for _, kind in ipairs(WARNING_KINDS) do
    if counts[kind] then
      frame.add({ type = "label", caption = { "atm.warning-count", { "atm.warning-" .. kind }, counts[kind] } })
    end
  end
  if truncated then frame.add({ type = "label", caption = { "atm.overlay-truncated" } }) end
  if length_info then
    frame.add({ type = "label", caption = {
      "atm.train-length", string.format("%.1f", plan.train_length), length_info.carriages,
      { "atm.source-" .. length_info.source },
    } })
  end
  -- Instant build: a cheat, so only admins may use it (in single player you are one).
  frame.add({
    type = "checkbox", name = "atm-instant", caption = { "atm.instant" },
    tooltip = { player.admin and "atm.instant-tooltip" or "atm.instant-admin-only" },
    state = player.admin and storage.atm_instant and storage.atm_instant[player.index] or false,
    enabled = player.admin,
  })
  local buttons = frame.add({ type = "flow", direction = "horizontal" })
  buttons.add({ type = "button", name = "atm-confirm", caption = { "atm.confirm" }, style = "confirm_button" })
  buttons.add({ type = "button", name = "atm-cancel", caption = { "atm.cancel" }, style = "back_button" })
  frame.location = { x = 20, y = 200 }
end

local PROGRESS = "atm-progress-frame"

-- Small window while a plan is computed over several ticks.
function M.show_progress(player, fraction, stage)
  M.clear_progress(player)
  local frame = player.gui.screen.add({ type = "frame", name = PROGRESS, direction = "vertical", caption = { "atm.planning-title" } })
  frame.add({ type = "label", name = "stage", caption = { "atm.stage-" .. stage } })
  frame.add({ type = "progressbar", name = "bar", value = fraction }).style.horizontally_stretchable = true
  frame.add({ type = "button", name = "atm-cancel-plan", caption = { "atm.cancel" }, style = "back_button" })
  frame.style.minimal_width = 260
  frame.location = { x = 20, y = 200 }
end

function M.update_progress(player, fraction, stage)
  local frame = player.gui.screen[PROGRESS]
  if not frame then return M.show_progress(player, fraction, stage) end
  frame.bar.value = fraction
  frame.stage.caption = { "atm.stage-" .. stage }
end

function M.clear_progress(player)
  local frame = player.gui.screen[PROGRESS]
  if frame then frame.destroy() end
end

function M.clear(player)
  local list = storage.atm_renders and storage.atm_renders[player.index]
  if list then
    for _, object in ipairs(list) do
      if object.valid then object.destroy() end
    end
    storage.atm_renders[player.index] = nil
  end
  local frame = player.gui.screen[FRAME]
  if frame then frame.destroy() end
end

function M.show(player, plan, length_info)
  M.clear(player)
  local list = render_list(player)
  -- All objects go on the plan surface and are visible only to this player.
  local function draw(kind, args)
    args.surface = plan.surface_index
    args.players = { player }
    list[#list + 1] = rendering[kind](args)
  end
  for _, placement in ipairs(plan.placements) do draw_placement(draw, placement) end
  for _, entity in ipairs(plan.removals) do draw_removal(draw, entity) end
  local truncated = draw_warnings(draw, plan.warnings)
  open_gui(player, plan, length_info, truncated)
end

return M
