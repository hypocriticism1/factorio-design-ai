-- Offline check of scripts/planner.lua against a recorded fda-scan.txt (texlua / Lua 5.2+).
-- usage: texlua tests/offline_planner.lua <protos.lua> <fda-scan.txt> <out.lua>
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
}
local planner = require("scripts.planner")
local t0 = os.clock()
local sc = planner.scan(surface, {x = 0, y = 0}, 224)
local p, err = planner.plan_circuit_factory(sc, {solar = true})
if not p then print("FAIL", err) os.exit(1) end
print(string.format("entities=%d wires=%d time=%.2fs", #p.ents, #p.wire_list, os.clock() - t0))
for _, n in ipairs(p.notes) do print("  " .. n) end
local f = io.open(arg[3], "w")
for _, e in ipairs(p.ents) do f:write(string.format("%s %.1f %.1f %d %s\n", e.name, e.x, e.y, e.dir, e.recipe or "-")) end
f:close()
