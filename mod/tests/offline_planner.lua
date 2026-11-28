-- Offline check of scripts/planner.lua against a recorded fda-scan.txt (texlua / Lua 5.2+).
-- usage: texlua tests/offline_planner.lua <protos.lua> <fda-scan.txt> <out.txt> [product]
FDA_DEBUG = os.getenv("FDA_DEBUG")
package.path = "factorio-design-ai/?.lua;" .. package.path
prototypes = {entity = dofile(arg[1])}
local res, water, cliffs = {}, {}, {}
for line in io.lines(arg[2]) do
  local f = {}
  for p in line:gmatch("[^\t]+") do f[#f + 1] = p end
  if f[1] == "R" then
    res[#res + 1] = {name = f[2], type = "resource", position = {x = tonumber(f[3]), y = tonumber(f[4])}, amount = tonumber(f[5]),
                     force = {name = "neutral"}}
  elseif f[1] == "W" then water[#water + 1] = {position = {x = tonumber(f[2]), y = tonumber(f[3])}}
  elseif f[1] == "C" then
    cliffs[#cliffs + 1] = {type = "cliff", force = {name = "neutral"},
      bounding_box = {left_top = {x = tonumber(f[2]), y = tonumber(f[3])}, right_bottom = {x = tonumber(f[4]), y = tonumber(f[5])}}}
  end
end
WATERSET = {}
for _, t in ipairs(water) do WATERSET[t.position.x .. "," .. t.position.y] = true end
defines = {build_check_type = {manual = 0}}
for _, t in ipairs(water) do t.name = "water" end
local surface = {
  find_entities_filtered = function(q)
    if q.type == "resource" then return res end
    if q.type == "cliff" then return cliffs end
    local all = {}
    for _, e in ipairs(res) do all[#all + 1] = e end
    for _, e in ipairs(cliffs) do all[#all + 1] = e end
    return all
  end,
  find_tiles_filtered = function() return water end,
  -- stub for the game's placement rule: a pump facing dir needs water in that direction
  can_place_entity = function(q)
    if q.name ~= "offshore-pump" then return true end
    local st = ({[0] = {0, -1}, [4] = {1, 0}, [8] = {0, 1}, [12] = {-1, 0}})[q.direction]
    local wx, wy = math.floor(q.position[1]) + st[1], math.floor(q.position[2]) + st[2]
    return WATERSET[wx .. "," .. wy] == true
  end,
}
local planner = require("scripts.planner")
local t0 = os.clock()
local sc = planner.scan(surface, {x = 0, y = 0}, 224)
local KITS = {
  ["mid-solar-legacy"] = nil,   -- the verified v0.2 kit (no underground belts)
  ["mid-solar"] = {tier = "mid", furnace = "electric-furnace", pole = "medium-electric-pole", ins = "fast-inserter",
                   power = "solar", ug = true, split = true},
  ["early-steam"] = {tier = "early", furnace = "stone-furnace", pole = "small-electric-pole", ins = "inserter", power = "steam", ug = true, split = true},
  ["mid-steel-steam"] = {tier = "mid", furnace = "steel-furnace", pole = "medium-electric-pole", ins = "fast-inserter", power = "steam", coal_feed = "long", ug = true, split = true},
}
local kit = KITS[arg[5] or "mid-solar-legacy"]
local p, err
local g = planner.graph(arg[4], (kit or planner.DEFAULT_KIT).tier)
if g then p, err = planner.plan_graph(sc, g, kit or planner.DEFAULT_KIT)
else p, err = planner.plan_factory(sc, arg[4] or "electronic-circuit", {kit = kit}) end
if not p then print("FAIL", err) os.exit(1) end
print(string.format("entities=%d wires=%d time=%.2fs", #p.ents, #p.wire_list, os.clock() - t0))
for _, n in ipairs(p.notes) do print("  " .. n) end
local f = io.open(arg[3], "w")
for _, e in ipairs(p.ents) do f:write(string.format("%s %.1f %.1f %d %s\n", e.name, e.x, e.y, e.dir, e.recipe or e.ug or "-")) end
f:close()
