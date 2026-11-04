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

-- Placements per locale key: rail, chain, and buoy, chain-buoy (Cargo Ships).
local function count_kinds(placements)
  local counts = { rail = 0, chain = 0, buoy = 0, ["chain-buoy"] = 0 }
  for _, placement in ipairs(placements) do
    local key = placement.waterway and (placement.kind == "chain" and "chain-buoy" or "buoy") or placement.kind
    counts[key] = counts[key] + 1
  end
  return counts
end

-- What to do where every signal spot of a joint is taken by other entities.
M.TAKEN_POLICIES = { "move", "ask", "demolish" }

local function policy_index(policy)
  for i, p in ipairs(M.TAKEN_POLICIES) do if p == policy then return i end end
  return 1
end

local function blocker_names(conflict)
  local names = {}
  for _, e in ipairs(conflict.blockers) do
    if e.valid then
      names[#names + 1] = e.type == "entity-ghost" and { "atm.ghost-of", e.ghost_prototype.localised_name } or e.localised_name
    end
  end
  -- A localised list: "", a, ", ", b, ...
  local list = { "" }
  for i, name in ipairs(names) do
    if i > 1 then list[#list + 1] = ", " end
    list[#list + 1] = name
    if i == 4 and #names > 4 then list[#list + 1] = ", ..." break end
  end
  return list
end

-- "Ask" mode: one row per taken spot (tick to demolish), all/none buttons,
-- previous/next, and a camera on the current spot.
local function add_taken_rows(frame, plan, taken)
  local conflicts = plan.conflicts
  frame.add({ type = "label", caption = { "atm.taken-ask", #conflicts } })
  local buttons = frame.add({ type = "flow", direction = "horizontal" })
  buttons.add({ type = "button", name = "atm-taken-all", caption = { "atm.taken-all" } })
  buttons.add({ type = "button", name = "atm-taken-none", caption = { "atm.taken-none" } })
  buttons.add({ type = "button", name = "atm-taken-prev", caption = "<", style = "tool_button" })
  buttons.add({ type = "button", name = "atm-taken-next", caption = ">", style = "tool_button", tooltip = { "atm.taken-next" } })
  local current = conflicts[taken.current]
  local camera = frame.add({ type = "camera", name = "atm-taken-camera", position = current.position,
    surface_index = plan.surface_index, zoom = 1.5 })
  camera.style.width, camera.style.height = 320, 180
  local pane = frame.add({ type = "scroll-pane", direction = "vertical" })
  pane.style.maximal_height = 200
  for k, conflict in ipairs(conflicts) do
    local row = pane.add({ type = "flow", direction = "horizontal" })
    row.style.vertical_align = "center"
    row.add({ type = "checkbox", name = "atm-taken-pick-" .. k, tags = { conflict = k },
      state = taken.demolish[k] or false,
      caption = { "", k == taken.current and "▶ " or "", "#", k, ": ", blocker_names(conflict) } })
    row.add({ type = "sprite-button", name = "atm-taken-show-" .. k, tags = { conflict = k }, sprite = "utility/search",
      style = "mini_button", tooltip = { "atm.taken-show-tooltip" } })
  end
end

local function add_taken_section(player, frame, plan, taken)
  local flow = frame.add({ type = "flow", direction = "horizontal" })
  flow.add({ type = "label", caption = { "atm.taken-label" }, tooltip = { "atm.taken-tooltip" } })
  local items = {}
  for i, p in ipairs(M.TAKEN_POLICIES) do items[i] = { "atm.taken-policy-" .. p } end
  flow.add({ type = "drop-down", name = "atm-taken-policy", items = items, selected_index = policy_index(taken.policy),
    tooltip = { "atm.taken-tooltip" } })
  local conflicts = plan.conflicts or {}
  if #conflicts == 0 then return end
  if taken.policy == "demolish" then
    frame.add({ type = "label", caption = { "atm.taken-demolish-count", #conflicts, #plan.demolitions } })
  elseif taken.policy == "ask" then
    add_taken_rows(frame, plan, taken)
  end
end

local function open_gui(player, plan, length_info, truncated, taken)
  local frame = player.gui.screen.add({ type = "frame", name = FRAME, direction = "vertical", caption = { "atm.preview-title" } })
  local counts = count_kinds(plan.placements)
  frame.add({ type = "label", caption = { "atm.placements-rail", counts.rail } })
  frame.add({ type = "label", caption = { "atm.placements-chain", counts.chain } })
  for _, key in ipairs({ "buoy", "chain-buoy" }) do
    if counts[key] > 0 then frame.add({ type = "label", caption = { "atm.placements-" .. key, counts[key] } }) end
  end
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
  add_taken_section(player, frame, plan, taken)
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

-- Entities in the way of a signal, boxed and numbered like the window rows.
local function draw_conflicts(draw, conflicts)
  for k, conflict in ipairs(conflicts or {}) do
    for _, e in ipairs(conflict.blockers) do
      if e.valid then
        local box = e.selection_box
        draw("draw_rectangle", { color = COLORS.warning, width = 3, left_top = box.left_top, right_bottom = box.right_bottom })
      end
    end
    draw("draw_text", { text = "#" .. k, color = COLORS.warning, target = { x = conflict.position.x, y = conflict.position.y - 1 },
      scale = 1.2, alignment = "center", vertical_alignment = "middle" })
  end
end

-- Rebuilds only the window (the "ask" rows changed).
function M.refresh_gui(player, plan, length_info, taken)
  local frame = player.gui.screen[FRAME]
  local location = frame and frame.location
  if frame then frame.destroy() end
  open_gui(player, plan, length_info, taken.truncated, taken)
  if location then player.gui.screen[FRAME].location = location end
end

-- taken: { policy = "move"|"ask"|"demolish", demolish = { [conflict index] = bool }, current = index }
function M.show(player, plan, length_info, taken)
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
  draw_conflicts(draw, plan.conflicts)
  taken.truncated = truncated
  open_gui(player, plan, length_info, truncated, taken)
end

return M
