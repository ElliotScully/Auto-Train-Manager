-- Test-only prototypes: a roboport that needs no power and fast robots, so
-- cases can let real construction robots build a plan within a few hundred
-- ticks. Robots refuse some spots that script placement accepts.
local roboport = table.deepcopy(data.raw["roboport"]["roboport"])
roboport.name = "atm-test-roboport"
roboport.energy_source = { type = "void" }
roboport.construction_radius = 150
roboport.logistics_radius = 10
roboport.minable = nil

local robot = table.deepcopy(data.raw["construction-robot"]["construction-robot"])
robot.name = "atm-test-robot"
robot.speed = 1
robot.max_speed = 1
robot.max_energy = "0J"
robot.energy_per_move = "0J"
robot.energy_per_tick = "0J"

local robot_item = table.deepcopy(data.raw["item"]["construction-robot"])
robot_item.name = "atm-test-robot"
robot_item.place_result = "atm-test-robot"
robot.minable = { mining_time = 0.1, result = "atm-test-robot" }

data:extend({ roboport, robot, robot_item })
