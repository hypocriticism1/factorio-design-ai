-- Offline check of scripts/planner.lua against a recorded fda-scan.txt (texlua / Lua 5.2+).
-- usage: texlua tests/offline_planner.lua <protos.lua> <fda-scan.txt> <out.txt> [product]
FDA_DEBUG = os.getenv("FDA_DEBUG")
FDA_BUS = os.getenv("FDA_BUS")
package.path = "factorio-design-ai/?.lua;" .. package.path
prototypes = {entity = dofile(arg[1])}
if os.getenv("FDA_STEPS") then
  helpers = {create_profiler = function()
    local t0, t1 = os.clock(), nil
    return setmetatable({stop = function(self) t1 = os.clock() end},
                        {__tostring = function() return string.format("%.2fs", (t1 or os.clock()) - t0) end})
  end}
end
local res, water, cliffs = {}, {}, {}
local enemies = {}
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
  elseif f[1] == "E" then
    enemies[#enemies + 1] = {type = "unit-spawner", force = {name = "enemy"},
      bounding_box = {left_top = {x = tonumber(f[2]), y = tonumber(f[3])}, right_bottom = {x = tonumber(f[4]), y = tonumber(f[5])}}}
  end
end
WATERSET = {}
for _, t in ipairs(water) do WATERSET[t.position.x .. "," .. t.position.y] = true end
defines = {build_check_type = {manual = 0}}
for _, t in ipairs(water) do t.name = "water" end
local function inarea(pos, a)
  if not a then return true end
  return pos.x >= a[1][1] and pos.x <= a[2][1] and pos.y >= a[1][2] and pos.y <= a[2][2]
end
local function filt(list, a, name)
  local out = {}
  for _, e in ipairs(list) do
    local pos = e.position or {x = e.bounding_box.left_top.x, y = e.bounding_box.left_top.y}
    if (not name or e.name == name) and inarea(pos, a) then out[#out + 1] = e end
  end
  return out
end
local surface = {
  find_entities_filtered = function(q)
    if q.name == "crude-oil" then return filt(res, q.area, "crude-oil") end
    if q.type == "resource" then return filt(res, q.area) end
    if q.type == "cliff" then return filt(cliffs, q.area) end
    if q.invert then return filt(enemies, q.area) end
    local all = {}
    for _, e in ipairs(filt(res, q.area)) do all[#all + 1] = e end
    for _, e in ipairs(filt(cliffs, q.area)) do all[#all + 1] = e end
    return all
  end,
  find_tiles_filtered = function(q) return filt(water, q.area) end,
  count_entities_filtered = function(q) return 0 end,
  -- stub for the game's placement rule: a pump facing dir needs water in that direction
  can_place_entity = function(q)
    if q.name ~= "offshore-pump" then return true end
    local st = ({[0] = {0, -1}, [4] = {1, 0}, [8] = {0, 1}, [12] = {-1, 0}})[q.direction]
    local wx, wy = math.floor(q.position[1]) + st[1], math.floor(q.position[2]) + st[2]
    return WATERSET[wx .. "," .. wy] == true
  end,
}
RSTAT = os.getenv("FDA_RSTAT") and {n = 0, seen = 0, fail = 0, fseen = 0}
local planner = require("scripts.planner")
local t0 = os.clock()
local cx, cy, rad = 0, 0, 224
for line in io.lines(arg[2]) do
  local a, b, r = line:match("^S\t%d+\t(%d+)\t(-?%d+)\t(-?%d+)")
  if a then cx, cy, rad = tonumber(b), tonumber(r), tonumber(a) - 100 end
  break
end
if os.getenv("FDA_CENTER") then
  local a, b, r = os.getenv("FDA_CENTER"):match("(-?%d+),(-?%d+),(%d+)")
  cx, cy, rad = tonumber(a), tonumber(b), tonumber(r)
end
if os.getenv("FDA_PROF") then
  PROF = {}
  debug.sethook(function()
    local info = debug.getinfo(2, "Sl")
    if info then local k = info.short_src:match("[^/]*$") .. ":" .. (info.currentline or 0); PROF[k] = (PROF[k] or 0) + 1 end
  end, "", 1000)
end
local sc = planner.scan(surface, {x = cx, y = cy}, rad)
if os.getenv("FDA_OIL") then print("scan_oil", planner.scan_oil(sc, surface, 1000, tonumber(os.getenv("FDA_OIL")) or 21)) end
local KITS = {
  ["mid-solar-legacy"] = nil,   -- the verified v0.2 kit (no underground belts)
  ["mid-solar"] = {tier = "mid", furnace = "electric-furnace", pole = "medium-electric-pole", ins = "fast-inserter",
                   power = "solar", ug = true, split = true, pump = true},
  ["early-steam"] = {tier = "early", furnace = "stone-furnace", pole = "small-electric-pole", ins = "inserter", power = "steam", ug = true, split = true, pump = true},
  ["mid-steel-steam"] = {tier = "mid", furnace = "steel-furnace", pole = "medium-electric-pole", ins = "fast-inserter", power = "steam", coal_feed = "long", ug = true, split = true, pump = true},
  ["mid-elec-steam"] = {tier = "mid", furnace = "electric-furnace", pole = "medium-electric-pole", ins = "fast-inserter", power = "steam", ug = true, split = true, pump = true},
}
local kit = KITS[arg[5] or "mid-solar-legacy"]
if kit and os.getenv("FDA_RAIL") then kit.rail = true end
if kit and os.getenv("FDA_ROBOTS") then kit.robots = true; kit.bootsolar = os.getenv("FDA_ROBOTS") == "solar" end
local p, err
local g = planner.graph(arg[4], (kit or planner.DEFAULT_KIT).tier)
if g then p, err = planner.plan_graph(sc, g, kit or planner.DEFAULT_KIT)
else p, err = planner.plan_factory(sc, arg[4] or "electronic-circuit", {kit = kit}) end
if not p then print("FAIL", err) os.exit(1) end
if RSTAT then print("RSTAT", RSTAT.n, RSTAT.seen, RSTAT.fail, RSTAT.fseen) end
if PROF then
  debug.sethook()
  local arr = {}
  for k, v in pairs(PROF) do arr[#arr + 1] = {k, v} end
  table.sort(arr, function(a, b) return a[2] > b[2] end)
  for i = 1, math.min(25, #arr) do print("PROF", arr[i][1], arr[i][2]) end
end
print(string.format("entities=%d wires=%d time=%.2fs", #p.ents, #p.wire_list, os.clock() - t0))
for _, n in ipairs(p.notes) do print("  " .. n) end
if os.getenv("FDA_STEPS") then for _, st in ipairs(planner.steps) do print("STEP", st[2], tostring(st[4])) end end
local f = io.open(arg[3], "w")
for _, e in ipairs(p.ents) do f:write(string.format("%s %.1f %.1f %d %s %s\n", e.name, e.x, e.y, e.dir, e.recipe or e.ug or e.prio or "-", e.hub and "H" or tostring(e.stage or 2))) end
f:close()
if p.probes then
  local g = io.open(arg[3] .. ".probes", "w")
  for _, pr in ipairs(p.probes) do g:write(string.format("%s %d %d\n", pr[1], pr[2], pr[3])) end
  g:close()
end

local g = io.open(arg[3] .. ".wires", "w")
for _, w in ipairs(p.wire_list or {}) do g:write(w[1] .. " " .. w[2] .. "\n") end
g:close()
