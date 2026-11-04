-- What the planner and executor need to know about Cargo Ships (optional
-- dependency). Its waterways are rails of the usual rail types, its buoys
-- are rail and chain signals and its ports are train stops, so the rest of
-- the mod handles them by type; only the names below differ. Without Cargo
-- Ships none of these names exist and nothing here matches.
local M = {}

local WATERWAYS = {
  ["straight-waterway"] = true, ["half-diagonal-waterway"] = true,
  ["curved-waterway-a"] = true, ["curved-waterway-b"] = true,
  ["legacy-straight-waterway"] = true, ["legacy-curved-waterway"] = true,
}
local WATERWAY_NAMES = {}
for name in pairs(WATERWAYS) do WATERWAY_NAMES[#WATERWAY_NAMES + 1] = name end
table.sort(WATERWAY_NAMES)

-- A bridge is Cargo Ships' own crossing block: invisible rails across three
-- waterways, closed off on every side by invisible chain signals. The mod
-- builds and removes these itself, so they are never touched here.
local BRIDGE_RAILS = { ["invisible-rail"] = true, ["legacy-invisible-rail"] = true }
local BRIDGE_SIGNALS = { ["invisible-chain-signal"] = true }

local SIGNALS = {
  rail = { rail = "rail-signal", chain = "rail-chain-signal" },
  waterway = { rail = "buoy", chain = "chain_buoy" },
}

function M.is_waterway(rail)
  return WATERWAYS[rail.name] == true
end

function M.is_bridge_rail(rail)
  return BRIDGE_RAILS[rail.name] == true
end

function M.is_bridge_signal(signal)
  return BRIDGE_SIGNALS[signal.name] == true
end

-- Signal entity name for kind "rail" | "chain" on a waterway or a rail.
function M.signal_name(kind, waterway)
  return SIGNALS[waterway and "waterway" or "rail"][kind]
end

-- Whether a built signal suits the rails it is attached to: a buoy on a
-- waterway, any other signal on a rail.
function M.signal_fits(signal, rails)
  local buoy = signal.name == SIGNALS.waterway.rail or signal.name == SIGNALS.waterway.chain
  return buoy == (rails[1] ~= nil and M.is_waterway(rails[1]))
end

-- True when the water tile at `position` must stay water: a waterway runs
-- on it or within 2 tiles, and a cover tile (landfill) there would cut the
-- waterway off or block ships. (Entity filters refuse unknown names, hence
-- the check for Cargo Ships.)
local KEEP_WATER_MARGIN = 2
function M.keep_water(surface, position)
  if not prototypes.entity[WATERWAY_NAMES[1]] then return false end
  local x, y, m = math.floor(position.x), math.floor(position.y), KEEP_WATER_MARGIN
  return surface.count_entities_filtered { name = WATERWAY_NAMES,
    area = { { x - m, y - m }, { x + 1 + m, y + 1 + m } } } > 0
end

return M
