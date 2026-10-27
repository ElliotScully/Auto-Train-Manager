-- Builds every blueprint of bp_list.lua (written by tests/bp_check.sh into
-- a copy of this mod) on a lab surface of its own when the map is created,
-- signals and stops included, so tests/save-check can plan each one.
local list = require("bp_list")

local function lab_surface(name, box)
  local surface = game.create_surface(name, { width = 2048, height = 2048 })
  local cx, cy = (box[1] + box[3]) / 2, (box[2] + box[4]) / 2
  local radius = math.ceil(math.max(box[3] - box[1], box[4] - box[2]) / 64) + 2
  surface.request_to_generate_chunks({ cx, cy }, radius)
  surface.force_generate_chunk_requests()
  local area = { { box[1] - 12, box[2] - 12 }, { box[3] + 12, box[4] + 12 } }
  local tiles = {}
  for x = math.floor(area[1][1]), math.ceil(area[2][1]) do
    for y = math.floor(area[1][2]), math.ceil(area[2][2]) do tiles[#tiles + 1] = { name = "lab-dark-1", position = { x, y } } end
  end
  surface.set_tiles(tiles)
  for _, e in ipairs(surface.find_entities(area)) do
    if e.type ~= "character" then e.destroy() end
  end
  return surface
end

script.on_init(function()
  local inventory = game.create_inventory(1)
  local stack = inventory[1]
  for n, bp in ipairs(list) do
    stack.clear()
    if stack.import_stack(bp.string) ~= 1 and stack.is_blueprint then
      local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
      for _, e in ipairs(stack.get_blueprint_entities() or {}) do
        x0, y0 = math.min(x0, e.position.x), math.min(y0, e.position.y)
        x1, y1 = math.max(x1, e.position.x), math.max(y1, e.position.y)
      end
      if x0 < math.huge then
        -- The blueprint lands centred on the build position: clear a floor
        -- that size around the origin.
        local hw, hh = (x1 - x0) / 2 + 4, (y1 - y0) / 2 + 4
        local surface = lab_surface(string.format("bp%03d", n), { -hw, -hh, hw, hh })
        for _, at in ipairs({ { 0, 0 }, { 1, 1 }, { 1, 0 }, { 0, 1 } }) do
          local ghosts = stack.build_blueprint { surface = surface, force = "player", position = at,
            build_mode = defines.build_mode.forced, skip_fog_of_war = false }
          if #ghosts > 0 then break end
        end
        -- Rails before what stands on them: revive in passes until nothing changes.
        local revived, pass = 1, 0
        while revived > 0 and pass < 6 do
          revived, pass = 0, pass + 1
          for _, g in ipairs(surface.find_entities_filtered { name = "entity-ghost" }) do
            if g.valid and g.revive() then revived = revived + 1 end
          end
        end
        local left = #surface.find_entities_filtered { name = "entity-ghost" }
        local rails = #surface.find_entities_filtered { type = { "straight-rail", "curved-rail-a", "curved-rail-b", "half-diagonal-rail",
          "elevated-straight-rail", "elevated-curved-rail-a", "elevated-curved-rail-b", "elevated-half-diagonal-rail", "rail-ramp",
          "legacy-straight-rail", "legacy-curved-rail" } }
        local signals = #surface.find_entities_filtered { type = { "rail-signal", "rail-chain-signal" } }
        print(string.format("ATM-BP %s %q rails %d signals %d ghosts_left %d", surface.name, bp.name, rails, signals, left))
      end
    else
      print(string.format("ATM-BP skip %q (not a blueprint)", bp.name))
    end
  end
  inventory.destroy()
end)
