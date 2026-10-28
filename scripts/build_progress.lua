-- Per-player window shown while construction bots build a plan: how much is
-- left, and a button to let the paused trains go early.
local M = {}

local FRAME = "atm-build-frame"

local function open(player)
  local frame = player.gui.screen.add({ type = "frame", name = FRAME, direction = "vertical", caption = { "atm.building-title" } })
  frame.add({ type = "progressbar", name = "bar" }).style.horizontally_stretchable = true
  frame.add({ type = "label", name = "steps" })
  frame.add({ type = "label", name = "trains" })
  frame.add({ type = "button", name = "atm-unpause", caption = { "atm.unpause" }, tooltip = { "atm.unpause-tooltip" } })
  frame.style.minimal_width = 260
  frame.location = { x = 20, y = 520 }
  return frame
end

-- status: { total = steps in all the player's jobs, pending = steps not done yet, paused = trains held }
function M.update(player, status)
  local frame = player.gui.screen[FRAME] or open(player)
  local done = status.total - status.pending
  frame.bar.value = status.total > 0 and done / status.total or 1
  frame.steps.caption = { "atm.building-steps", done, status.total }
  frame.trains.caption = { "atm.building-trains", status.paused }
  frame["atm-unpause"].enabled = status.paused > 0
end

function M.clear(player)
  local frame = player.gui.screen[FRAME]
  if frame then frame.destroy() end
end

return M
