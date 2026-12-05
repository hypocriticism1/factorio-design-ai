-- Builds the advanced oil block (oil2) with the planner's own pipe router on an empty map and
-- prints it as JSON-ish Lua data for graph.py. Run: texlua tests/make_oil2.lua /tmp/protos.lua
package.path = "factorio-design-ai/?.lua;" .. package.path
defines = {direction = {north = 0, east = 4, south = 8, west = 12}}
prototypes = {entity = dofile(arg[1])}
local planner = require("scripts.planner")
local Plan = planner._Plan
local N, E, S, W = 0, 4, 8, 12
local function K(x, y) return (x + 1e6) * 2000003 + (y + 1e6) end
local sc = {blocked = {}, ore = {}, ore_box = {}, res = {}, water = {}, wells = {}, center = {x = 0, y = 0},
            can_place = function() return true end}
local p = setmetatable({sc = sc, ents = {}, occ = {}, forbidden = {}, notes = {}, pole = "medium-electric-pole",
                        ug_axis = {}, tunnel = true, fnet = {}, pug_axis = {}}, Plan)
-- outer frame: keep everything inside x -1..30, y -1..23
for x = -3, 32 do for y = -3, 25 do
  if x < -1 or x > 30 or y < -1 or y > 23 then sc.blocked[K(x, y)] = "frame" end
end end

local function plant(cx, recipe, f1, f2, o1, o2)
  -- chemical plant facing south at centre (cx + 0.5, 5.5): inputs at y=7 (box1 right, box2 left),
  -- outputs at y=3 (box1 right, box2 left)
  p:add("chemical-plant", cx + 0.5, 5.5, S, recipe)
  local t = {in1 = {cx + 1, 7}, in2 = {cx - 1, 7}, out1 = {cx + 1, 3}, out2 = {cx - 1, 3}}
  p.fnet[K(cx + 1, 7)] = f1 or "x"; p.fnet[K(cx - 1, 7)] = f2 or "x"
  p.fnet[K(cx + 1, 3)] = o1 or "x"; p.fnet[K(cx - 1, 3)] = o2 or "x"
  return t
end
LU = plant(1, "lubricant", "heavy-oil", nil, "lubricant")
HC = plant(6, "heavy-oil-cracking", "water", "heavy-oil", "light-oil")
LC = plant(11, "light-oil-cracking", "water", "light-oil", "petroleum-gas")
SU = plant(16, "sulfur", "water", "petroleum-gas")
AC = plant(21, "sulfuric-acid", "water", nil, "sulfuric-acid")
PL = plant(26, "plastic-bar", "petroleum-gas")
-- refinery facing north at (9.5, 17.5): x 7..11, y 15..19
p:add("oil-refinery", 9.5, 17.5, N, "advanced-oil-processing")
R = {water = {8, 20}, crude = {10, 20}, heavy = {7, 14}, light = {9, 14}, pet = {11, 14}}
p.fnet[K(8, 20)] = "water"; p.fnet[K(10, 20)] = "crude-oil"
p.fnet[K(7, 14)] = "heavy-oil"; p.fnet[K(9, 14)] = "light-oil"; p.fnet[K(11, 14)] = "petroleum-gas"

-- items
p:add("long-handed-inserter", 18.5, 5.5, W)     -- sulfur: sulfur plant (x=16) -> acid plant (x=20)
p:add("fast-inserter", 21.5, 3.5, N)            -- iron from (21,2)
p:add("transport-belt", 21.5, 2.5, S)           -- iron arrives from the north
p:add("fast-inserter", 25.5, 3.5, N)            -- coal from (25,2)
p:add("transport-belt", 25.5, 2.5, E)
p:add("long-handed-inserter", 27.5, 3.5, S)     -- plastic from the plant to (27,1)
for x = 27, 29 do p:add("transport-belt", x + 0.5, 1.5, E) end
-- item ports stay open
p.forbidden[K(21, 1)] = true; p.forbidden[K(21, 0)] = true
p.forbidden[K(24, 2)] = true; p.forbidden[K(23, 2)] = true
p.forbidden[K(30, 1)] = true

local pipes_of = {}
local function lay(fluid, from, to)
  local goal = {to[1], to[2]}
  p:pipe_connect(from, goal, fluid, fluid)
end
local function net_tiles(fluid)
  local t = {}
  for i, e in ipairs(p.ents) do
    if (e.name == "pipe" or e.name == "pipe-to-ground") and p.fnet[K(math.floor(e.x), math.floor(e.y))] == fluid then
      t[#t + 1] = {math.floor(e.x), math.floor(e.y)}
    end
  end
  return t
end
-- joins a fluid-box target to the existing network of that fluid
local function join(fluid, from)
  local best = {}
  for _, t in ipairs(net_tiles(fluid)) do
    for _, d in ipairs({{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) do
      local x, y = t[1] + d[1], t[2] + d[2]
      if p:fluid_ok(x, y, fluid) then
        best[#best + 1] = {math.abs(x - from[1]) + math.abs(y - from[2]), x, y}
      end
    end
  end
  table.sort(best, function(a, b) return a[1] < b[1] end)
  for i = 1, math.min(#best, 12) do
    local snap = p:snapshot()
    local ok, err = pcall(lay, fluid, from, {best[i][2], best[i][3]})
    if ok then return end
    p:restore(snap)
  end
  error("cannot join " .. fluid .. " from " .. from[1] .. "," .. from[2])
end

local function ok_or(msg, f, ...)
  local ok, err = pcall(f, ...)
  if not ok then print("FAIL", msg, type(err) == "table" and err.msg or err) os.exit(1) end
end
local steps = {
  heavy = function() lay("heavy-oil", R.heavy, HC.in2); join("heavy-oil", LU.in1) end,
  light = function() lay("light-oil", R.light, LC.in2); join("light-oil", HC.out1) end,
  pet = function() lay("petroleum-gas", R.pet, SU.in2); join("petroleum-gas", PL.in1); join("petroleum-gas", LC.out1) end,
  water = function()
    lay("water", {30, 21}, R.water)
    for _, t in ipairs({HC.in1, LC.in1, SU.in1, AC.in1}) do join("water", t) end
  end,
  crude = function() lay("crude-oil", {10, 23}, R.crude) end,
  lub = function() lay("lubricant", LU.out1, {2, -1}) end,
  acid = function() lay("sulfuric-acid", AC.out1, {22, -1}) end,
}
local names = {"water", "heavy", "light", "pet", "crude", "lub", "acid"}
local function perms(a, n, out)
  n = n or #a; out = out or {}
  if n == 1 then local c = {} for i, v in ipairs(a) do c[i] = v end out[#out + 1] = c return out end
  for i = 1, n do
    perms(a, n - 1, out)
    local j = (n % 2 == 0) and i or 1
    a[j], a[n] = a[n], a[j]
  end
  return out
end
function DRAW()
  local ch = {["chemical-plant"] = "C", ["oil-refinery"] = "R", ["transport-belt"] = "=", ["fast-inserter"] = "i",
              ["long-handed-inserter"] = "l", ["pipe-to-ground"] = "U", pump = "P"}
  for y = -1, 23 do
    local r = {}
    for x = -1, 30 do
      local k = K(x, y)
      local c = "."
      if p.occ[k] then
        local e = p.ents[p.occ[k]]
        c = ch[e.name] or "?"
        if e.name == "pipe" or e.name == "pipe-to-ground" then
          local f = p.fnet[k] or "?"
          c = ({["water"] = "w", ["crude-oil"] = "c", ["heavy-oil"] = "h", ["light-oil"] = "l", ["petroleum-gas"] = "p",
                ["lubricant"] = "u", ["sulfuric-acid"] = "a"})[f] or "?"
          if e.name == "pipe-to-ground" then c = c:upper() end
        end
      elseif p.fnet[k] then c = (p.fnet[k] == "x") and "x" or "*"
      elseif p.forbidden[k] then c = "f" end
      r[#r + 1] = c
    end
    print(string.format("%3d ", y) .. table.concat(r))
  end
end
if os.getenv("PARTIAL") then
  for n in os.getenv("PARTIAL"):gmatch("[^,]+") do print(n, pcall(steps[n])) end
  DRAW() os.exit(0)
end
local base = p:snapshot()
local done = false
local ORDERS = {
  {"crude", "heavy", "light", "pet", "water", "lub", "acid"},
  {"crude", "water", "heavy", "light", "pet", "lub", "acid"},
  {"lub", "acid", "crude", "heavy", "light", "pet", "water"},
  {"lub", "acid", "crude", "water", "heavy", "light", "pet"},
  {"lub", "acid", "heavy", "light", "pet", "crude", "water"},
  {"crude", "pet", "light", "heavy", "water", "lub", "acid"},
}
for _, order in ipairs(os.getenv("ALL") and perms(names) or ORDERS) do
  p:restore(base); base = p:snapshot()   -- restore hands over the snapshot's tables: copy again
  local cur = "?"
  local ok, err = pcall(function() for _, n in ipairs(order) do cur = n; steps[n]() end end)
  FAILS = FAILS or {}
  if not ok and not os.getenv("ALL") then print("order", table.concat(order, ","), "fails at", cur, type(err) == "table" and err.msg or tostring(err)) end
  if not ok then FAILS[cur] = (FAILS[cur] or 0) + 1; LASTERR = LASTERR or {}; LASTERR[cur] = type(err) == "table" and err.msg or tostring(err) end
  if ok then print("ORDER " .. table.concat(order, ",")) done = true break end
end
if not done then
  for k, v in pairs(FAILS) do print("FAILSTEP", k, v, LASTERR[k]) end
  print("FAIL no order works") os.exit(1)
end

-- dump
local minx, miny, maxx, maxy = 1e9, 1e9, -1e9, -1e9
for _, e in ipairs(p.ents) do
  minx, miny = math.min(minx, e.x - e.w / 2), math.min(miny, e.y - e.h / 2)
  maxx, maxy = math.max(maxx, e.x + e.w / 2), math.max(maxy, e.y + e.h / 2)
end
print(string.format("BOX %g %g %g %g", minx, miny, maxx, maxy))
for _, e in ipairs(p.ents) do
  local f = p.fnet[K(math.floor(e.x), math.floor(e.y))]
  print(string.format("E\t%s\t%g\t%g\t%d\t%s\t%s\t%s", e.name, e.x, e.y, e.dir or 0, e.recipe or "-",
        (e.name == "pipe" or e.name == "pipe-to-ground") and f or "-", e.ug or e.type or "-"))
end
-- unused fluid-box targets
for k, f in pairs(p.fnet) do
  if f == "x" then
    local x = math.floor(k / 2000003) - 1e6
    local y = k - (x + 1e6) * 2000003 - 1e6
    print(string.format("X\t%d\t%d", x, y))
  end
end
