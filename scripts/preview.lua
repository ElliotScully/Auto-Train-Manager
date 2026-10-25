-- Per-player preview of a plan: rendering objects plus a small confirm/cancel GUI.
local M = {}

local FRAME = "atm-preview-frame"

local COLORS = {
  rail = { 0.2, 0.9, 0.2 },
  chain = { 0.2, 0.5, 1.0 },
  removal = { 1.0, 0.15, 0.15 },
  warning = { 1.0, 0.6, 0.1 },
  two_way = { 0.6, 0.6, 0.6 },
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

local function outline_rails(draw, rails, color)
  for _, rail in ipairs(rails or {}) do
    if rail.valid then
      local box = rail.bounding_box
      draw("draw_rectangle", { color = color, width = 2, left_top = box.left_top, right_bottom = box.right_bottom })
    end
  end
end

local function draw_warning(draw, warning)
  local color = COLORS[warning.kind] or COLORS.warning
  outline_rails(draw, warning.rails, color)
  draw("draw_text", {
    text = { "atm.warning-" .. warning.kind },
    color = COLORS.warning,
    target = warning.position,
    scale = 1.2,
    alignment = "center",
    vertical_alignment = "middle",
  })
end

local function count_kinds(placements)
  local rail, chain = 0, 0
  for _, placement in ipairs(placements) do
    if placement.kind == "chain" then chain = chain + 1 else rail = rail + 1 end
  end
  return rail, chain
end

local function open_gui(player, plan, length_info)
  local frame = player.gui.screen.add({ type = "frame", name = FRAME, direction = "vertical", caption = { "atm.preview-title" } })
  local rail, chain = count_kinds(plan.placements)
  frame.add({ type = "label", caption = { "atm.placements-rail", rail } })
  frame.add({ type = "label", caption = { "atm.placements-chain", chain } })
  frame.add({ type = "label", caption = { "atm.removals", #plan.removals } })
  frame.add({ type = "label", caption = { "atm.kept", plan.stats and plan.stats.kept or 0 } })
  frame.add({ type = "label", caption = { "atm.warnings", #plan.warnings } })
  if length_info then
    frame.add({ type = "label", caption = {
      "atm.train-length", string.format("%.1f", plan.train_length), length_info.carriages,
      { "atm.source-" .. length_info.source },
    } })
  end
  local buttons = frame.add({ type = "flow", direction = "horizontal" })
  buttons.add({ type = "button", name = "atm-confirm", caption = { "atm.confirm" }, style = "confirm_button" })
  buttons.add({ type = "button", name = "atm-cancel", caption = { "atm.cancel" }, style = "back_button" })
  frame.location = { x = 20, y = 200 }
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
  for _, warning in ipairs(plan.warnings) do draw_warning(draw, warning) end
  open_gui(player, plan, length_info)
end

return M
