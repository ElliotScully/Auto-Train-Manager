local M = {}

function M.flying_text(player, text)
  player.create_local_flying_text({ text = text, create_at_cursor = true })
end

-- Unit-number set for a list of entities.
function M.unit_set(entities)
  local set = {}
  for _, entity in ipairs(entities) do
    if entity.valid then set[entity.unit_number] = true end
  end
  return set
end

return M
