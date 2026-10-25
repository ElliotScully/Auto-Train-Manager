-- Travel direction inference for selected rails.
-- Evidence from existing signals and train stops is propagated through rail
-- connections to a fixpoint, so the result does not depend on visiting order.
local rail_graph = require("scripts.rail_graph")

local M = {}

local FRONT = defines.rail_direction.front
local FLAG = { [defines.rail_direction.front] = 1, [defines.rail_direction.back] = 2 }

-- Returns:
--   toward[i] = rail end trains travel toward (only for one-way rails)
--   status[i] = "one_way" | "two_way" | "unknown"
function M.resolve(graph, signals, stops)
  local other_end = rail_graph.other_end
  local flags = {}
  for i = 1, #graph.rails do flags[i] = 0 end

  local queue, head = {}, 1
  local function add(i, rail_end)
    if not i then return end
    local f = FLAG[rail_end]
    if flags[i] % (2 * f) < f then -- bit not set yet
      flags[i] = flags[i] + f
      queue[#queue + 1] = { i, rail_end }
    end
  end

  for i = 1, #graph.rails do
    for _, rail_end in ipairs(rail_graph.ENDS) do
      local info = graph.ends[i][rail_end]
      if #signals.at(info.out_loc) > 0 then add(i, rail_end) end
      if #signals.at(info.in_loc) > 0 then add(i, other_end(rail_end)) end
      if info.alt_out_loc and #signals.at(info.alt_out_loc) > 0 then add(i, rail_end) end
      if info.alt_in_loc and #signals.at(info.alt_in_loc) > 0 then add(i, other_end(rail_end)) end
    end
  end
  for _, stop in ipairs(stops) do
    add(graph.index_of[stop.connected_rail.unit_number], stop.connected_rail_direction)
  end

  while head <= #queue do
    local i, rail_end = queue[head][1], queue[head][2]
    head = head + 1
    -- Rails after this end continue away from the shared joint.
    for _, nb in ipairs(graph.ends[i][rail_end].neighbours) do
      add(nb.index, other_end(nb.rail_end))
    end
    -- Rails before this rail feed into it, travelling toward the shared joint.
    for _, nb in ipairs(graph.ends[i][other_end(rail_end)].neighbours) do
      add(nb.index, nb.rail_end)
    end
  end

  local toward, status = {}, {}
  for i = 1, #graph.rails do
    local f = flags[i]
    if f == 3 then
      status[i] = "two_way"
    elseif f == 0 then
      status[i] = "unknown"
    else
      status[i] = "one_way"
      toward[i] = (f == 1) and FRONT or defines.rail_direction.back
    end
  end
  return toward, status
end

return M
