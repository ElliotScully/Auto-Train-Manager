local util = require("scripts.util")

local M = {}

local DEFAULT_CARRIAGE_LENGTH = 7

local function carriage_length(carriage)
  local proto = carriage.prototype
  local connection = proto.connection_distance
  local joint = proto.joint_distance
  if connection and joint then return connection + joint end
  return DEFAULT_CARRIAGE_LENGTH
end

local function train_tiles(train)
  local total = 0
  for _, carriage in ipairs(train.carriages) do
    total = total + carriage_length(carriage)
  end
  return total
end

local function train_on_rails(train, rail_set)
  for _, rail in ipairs(train.get_rails()) do
    if rail_set[rail.unit_number] then return true end
  end
  return false
end

-- Longest relevant train as {tiles, carriages}, or nil when none is found.
local function longest_train(surface, force, rails, stops)
  local best
  local function consider(train)
    if not (train and train.valid) then return end
    local tiles = train_tiles(train)
    if not best or tiles > best.tiles then
      best = { tiles = tiles, carriages = #train.carriages }
    end
  end

  local rail_set = util.unit_set(rails)
  for _, train in ipairs(game.train_manager.get_trains({ surface = surface, force = force })) do
    if train_on_rails(train, rail_set) then consider(train) end
  end
  for _, stop in ipairs(stops) do
    if stop.valid then
      for _, train in ipairs(stop.get_train_stop_trains()) do consider(train) end
    end
  end
  return best
end

-- Returns block length L in tiles and {source, carriages}.
function M.detect(surface, force, rails, stops)
  local settings_global = settings.global
  local margin = settings_global["atm-block-margin"].value
  local override = settings_global["atm-train-length-override"].value

  if override > 0 then
    return override * DEFAULT_CARRIAGE_LENGTH + margin, { source = "override", carriages = override }
  end

  local best = longest_train(surface, force, rails, stops or {})
  if best then
    return best.tiles + margin, { source = "detected", carriages = best.carriages }
  end

  local default = settings_global["atm-default-train-length"].value
  return default * DEFAULT_CARRIAGE_LENGTH + margin, { source = "default", carriages = default }
end

return M
