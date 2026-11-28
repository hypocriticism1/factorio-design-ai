-- In-game port of factorio_design.sim.planner (Python), validated on 5 random maps in Factorio 2.1.25.
-- Plans, around a centre point: an iron and a copper mining column (drills on ore, belt between them),
-- each continuing into a smelting column (inserter -> electric furnace -> inserter -> belt), the
-- electronic-circuit block, A*-routed plate belts, an optional solar + accumulator field, and the
-- electric pole network. The result is a list of entities; apply.lua places them.
local BLOCKS = require("scripts.blocks")
local GRAPHS = require("scripts.graphs")

local M = {}

local N, E, S, W = 0, 4, 8, 12
local REACH = {["medium-electric-pole"] = 9, ["substation"] = 18, ["small-electric-pole"] = 7.5}
local WATER = {"water", "deepwater", "water-green", "deepwater-green", "water-shallow", "water-mud", "out-of-map"}

local function K(x, y) return (x + 1000000) * 2000003 + (y + 1000000) end
local function round(v) return math.floor(v + 0.5) end

local size_cache = {}
local function esize(name, dir)
  local s = size_cache[name]
  if not s then
    local p = prototypes.entity[name]
    s = {p.tile_width, p.tile_height}
    size_cache[name] = s
  end
  if dir == E or dir == W then return s[2], s[1] end
  return s[1], s[2]
end

---------------------------------------------------------------------------- scan
-- ore[name][K] = amount, ore_box[name] = {x1, y1, x2, y2}, blocked[K] = reason
function M.scan(surface, center, radius, force)
  local area = {{center.x - radius, center.y - radius}, {center.x + radius, center.y + radius}}
  local sc = {ore = {}, ore_box = {}, blocked = {}, center = {x = math.floor(center.x), y = math.floor(center.y)},
              radius = radius, removable = 0, enemies = 0, water = {}, res = {}}
  for _, e in pairs(surface.find_entities_filtered{area = area, type = "resource"}) do
    local n = e.name
    sc.res[K(math.floor(e.position.x), math.floor(e.position.y))] = n   -- every resource: drills mine them all
    if n == "iron-ore" or n == "copper-ore" or n == "coal" or n == "stone" then
      local x, y = math.floor(e.position.x), math.floor(e.position.y)
      sc.ore[n] = sc.ore[n] or {}
      sc.ore[n][K(x, y)] = e.amount
      local b = sc.ore_box[n]
      if not b then sc.ore_box[n] = {x, y, x, y}
      else
        if x < b[1] then b[1] = x end
        if y < b[2] then b[2] = y end
        if x > b[3] then b[3] = x end
        if y > b[4] then b[4] = y end
      end
    end
  end
  for _, t in pairs(surface.find_tiles_filtered{area = area, name = WATER}) do
    local k = K(t.position.x, t.position.y)
    sc.blocked[k] = "water"
    if t.name ~= "out-of-map" then sc.water[#sc.water + 1] = {t.position.x, t.position.y} end
  end
  -- the game decides where an offshore pump may stand; the plan only asks
  sc.can_place = function(name, x, y, dir)
    return surface.can_place_entity{name = name, position = {x, y}, direction = dir, force = force or "player",
                                    build_check_type = defines.build_check_type.manual}
  end
  local function block_box(bb, why)
    for x = math.floor(bb.left_top.x), math.ceil(bb.right_bottom.x) - 1 do
      for y = math.floor(bb.left_top.y), math.ceil(bb.right_bottom.y) - 1 do
        sc.blocked[K(x, y)] = why
      end
    end
  end
  for _, c in pairs(surface.find_entities_filtered{area = area, type = "cliff"}) do block_box(c.bounding_box, "cliff") end
  -- everything already built (any force) is an obstacle; trees and rocks are removable
  for _, e in pairs(surface.find_entities_filtered{area = area}) do
    local t = e.type
    if t == "tree" or t == "simple-entity" or t == "fish" or t == "corpse" or t == "resource" or t == "cliff"
       or t == "character" or t == "item-entity" or t == "decorative" then
      if t == "tree" or t == "simple-entity" then sc.removable = sc.removable + 1 end
    elseif e.force and e.force.name == "enemy" then
      sc.enemies = sc.enemies + 1
      block_box(e.bounding_box, "enemy")
    else
      block_box(e.bounding_box, "built")
    end
  end
  return sc
end

---------------------------------------------------------------------------- plan object
local Plan = {}
Plan.__index = Plan
M._Plan = Plan  -- exposed for offline profiling

local function new_plan(sc)
  return setmetatable({sc = sc, ents = {}, occ = {}, forbidden = {}, notes = {}, pole = "medium-electric-pole",
                       ug_axis = {}, tunnel = false}, Plan)
end

function Plan:free_tile(x, y)
  local k = K(x, y)
  return not self.occ[k] and not self.sc.blocked[k] and not self.forbidden[k]
end

function Plan:free_rect(x0, y0, w, h)
  for i = 0, w - 1 do
    for j = 0, h - 1 do
      if not self:free_tile(x0 + i, y0 + j) then return false end
    end
  end
  return true
end

-- poles may stand on "forbidden" tiles (those only keep routed belts out), not on occupied/blocked ones
function Plan:pole_ok(cx, cy)
  local k = K(math.floor(cx), math.floor(cy))
  return not self.occ[k] and not self.sc.blocked[k]
end

function Plan:can(name, cx, cy, dir)
  local w, h = esize(name, dir or 0)
  return self:free_rect(round(cx - w / 2), round(cy - h / 2), w, h)
end

function Plan:add(name, cx, cy, dir, recipe)
  dir = dir or 0
  local w, h = esize(name, dir)
  local x0, y0 = round(cx - w / 2), round(cy - h / 2)
  local ok
  if REACH[name] and w == 1 then ok = self:pole_ok(cx, cy) else ok = self:free_rect(x0, y0, w, h) end
  if not ok then
    error({fda = true, msg = "tile conflict placing " .. name .. " at " .. cx .. "," .. cy})
  end
  local idx = #self.ents + 1
  self.ents[idx] = {name = name, x = cx, y = cy, w = w, h = h, dir = dir, recipe = recipe}
  for i = 0, w - 1 do
    for j = 0, h - 1 do self.occ[K(x0 + i, y0 + j)] = idx end
  end
  return idx
end

function Plan:snapshot()
  local ents, occ, forb, notes, ug = {}, {}, {}, {}, {}
  for i, e in ipairs(self.ents) do ents[i] = e end
  for k, v in pairs(self.occ) do occ[k] = v end
  for k, v in pairs(self.forbidden) do forb[k] = v end
  for i, n in ipairs(self.notes) do notes[i] = n end
  for k, v in pairs(self.ug_axis) do ug[k] = v end
  return {ents, occ, forb, notes, ug}
end

function Plan:restore(s)
  self.ents, self.occ, self.forbidden, self.notes, self.ug_axis = s[1], s[2], s[3], s[4], s[5]
end

local function fail(msg) error({fda = true, msg = msg}) end
local STEP4 = {[0] = {0, -1}, [4] = {1, 0}, [8] = {0, 1}, [12] = {-1, 0}}

-- keep the port tile and n tiles behind it (the way a belt comes in) free until connect() / coal_supply()
function Plan:reserve(port, n)
  local st = STEP4[port[3]]
  port.reserved = port.reserved or {}
  for d = 0, n do
    local k = K(port[1] - st[1] * d, port[2] - st[2] * d)
    if not self.occ[k] and not self.sc.blocked[k] and (d == 0 or not self.forbidden[k]) then
      self.forbidden[k] = true
      port.reserved[#port.reserved + 1] = k
    end
  end
  return port
end

-- Summed-area table of non-free tiles over a window: O(1) "is this rectangle free" queries.
local function new_sat(plan, x0, y0, x1, y1)
  local w = x1 - x0 + 1
  local t = {}
  local stride = w + 1
  for i = 0, w do t[i] = 0 end
  local j = 0
  for y = y0, y1 do
    j = j + 1
    local base, prev = j * stride, (j - 1) * stride
    t[base] = 0
    local acc = 0
    for i = 1, w do
      if not plan:free_tile(x0 + i - 1, y) then acc = acc + 1 end
      t[base + i] = t[prev + i] + acc
    end
  end
  return function(x, y, rw, rh)
    local i0, i1, j0, j1 = x - x0, x - x0 + rw, y - y0, y - y0 + rh
    return t[j1 * stride + i1] - t[j1 * stride + i0] - t[j0 * stride + i1] + t[j0 * stride + i0]
  end
end

---------------------------------------------------------------------------- mining + smelting
-- Column kinds (bx = x of the ore belt, y0 = top row):
--   electric  drills on both sides (pairs), electric furnaces 3x3 below (verified v0.2 layout)
--   coal      drills on the east side only: a drill drops ore on the belt's NEAR lane (east), coal
--             side-loads onto the west lane at (bx, yf); stone/steel furnaces 2x2 below, one inserter
--             each (v0.3a had the drills on the west side: ore and coal shared a lane and jammed)
--   mine      drills on both sides, no furnaces: raw ore (coal) leaves at (bx, yf)
-- ore tiles under a drill's 5x5 mining area; -1 if any other resource is there too (a drill mines
-- everything in its area: v0.3 test map 689207087 put stone on a coal belt and starved the furnaces)
local function count_ore(tiles, cx, cy, res, ore)
  local n = 0
  for x = math.floor(cx - 2.5), math.floor(cx + 2.5) - 1 do
    for y = math.floor(cy - 2.5), math.floor(cy + 2.5) - 1 do
      local k = K(x, y)
      local a = tiles[k]
      if a and a > 0 then n = n + 1
      elseif res and res[k] and res[k] ~= ore then return -1 end
    end
  end
  return n
end

local function mining_score(tiles, bx, y0, pairs, one_sided, res, ore)
  local worst = nil
  local xs = one_sided and {bx + 2.5} or {bx - 1.5, bx + 2.5}
  for k = 0, pairs - 1 do
    for _, cx in ipairs(xs) do
      local n = count_ore(tiles, cx, y0 + 3 * k + 1.5, res, ore)
      if n < 12 then return nil end
      if not worst or n < worst then worst = n end
    end
  end
  return worst
end

-- footprint rectangle of a column kind: x0, x1, y1 (inclusive; rows start at y0)
local function column_rect(kind, bx, y0, a, f)
  if kind == "electric" then return bx - 5, bx + 7, y0 + 3 * a + 3 * f + 1 end
  if kind == "coal" then return bx - 4, bx + 6, y0 + 3 * a + 2 * f + 1 end
  if kind == "coal2" then return bx - 5, bx + 7, y0 + 3 * a + 2 * f + 1 end
  return bx - 5, bx + 7, y0 + 3 * a + 1                      -- mine
end

function Plan:layout_free(bx, y0, pairs, furnaces, kind)
  local x0, x1, y1 = column_rect(kind or "electric", bx, y0, pairs, furnaces)
  for x = x0, x1 do
    for y = y0, y1 do
      local k = K(x, y)
      if self.sc.blocked[k] or self.occ[k] then return false end
    end
  end
  return true
end

-- best free site for a column on this ore; a = drill pairs (electric, mine) or drills (coal)
function Plan:find_site(ore, kind, a, f, rank, near)
  local tiles = self.sc.ore[ore]
  local box = self.sc.ore_box[ore]
  if not tiles then fail("no " .. ore .. " within the scanned radius") end
  local c = near or {self.sc.center.x, self.sc.center.y}
  -- ore coverage does not depend on the plan: score once per scan
  self.sc.score_cache = self.sc.score_cache or {}
  local one = kind == "coal"
  local ck = ore .. ":" .. a .. (one and ":1" or "")
  local sites = self.sc.score_cache[ck]
  if not sites then
    sites = {}
    for bx = box[1], box[3] do
      for y0 = box[2] - 2, box[4] do
        local score = mining_score(tiles, bx, y0, a, one, self.sc.res, ore)
        if score then sites[#sites + 1] = {bx, y0, score} end
      end
    end
    self.sc.score_cache[ck] = sites
  end
  local cands = {}
  for _, st in ipairs(sites) do
    local bx, y0, score = st[1], st[2], st[3]
    if self:layout_free(bx, y0, a, f, kind) then
      -- smelting columns prefer rich ground; a coal feed just takes the nearest workable spot
      cands[#cands + 1] = {kind == "mine" and 12 or math.min(score, 25), math.sqrt((bx - c[1]) ^ 2 + (y0 - c[2]) ^ 2), bx, y0}
    end
  end
  if #cands == 0 then fail("no free " .. ore .. " site large enough (" .. (one and a or 2 * a) .. " drills)") end
  table.sort(cands, function(p, q)
    if p[1] ~= q[1] then return p[1] > q[1] end
    if p[2] ~= q[2] then return p[2] < q[2] end
    if p[3] ~= q[3] then return p[3] < q[3] end
    return p[4] < q[4]
  end)
  local picked = {}
  for _, cd in ipairs(cands) do
    local ok = true
    for _, q in ipairs(picked) do
      if math.abs(cd[3] - q[3]) + math.abs(cd[4] - q[4]) < 12 then ok = false break end
    end
    if ok then picked[#picked + 1] = cd end
    if #picked > rank then break end
  end
  local pick = picked[math.min(rank + 1, #picked)]
  return pick[3], pick[4]
end

function Plan:mining_smelting(ore, pairs, furnaces, rank)
  local bx, y0 = self:find_site(ore, "electric", pairs, furnaces, rank)
  return self:place_column(ore, bx, y0, pairs, furnaces)
end

-- both-sided drill column + coal-fuelled 2x2 furnaces; coal comes on its own belt (x = bx-1) and a
-- long-handed inserter per furnace reaches over the ore belt. Needs medium poles (their 7x7 supply
-- area reaches the inserters from the east side). Returns plate out tile and the coal port.
function Plan:place_coal2_column(ore, bx, y0, pairs, furnaces, kit)
  local yf = y0 + 3 * pairs
  local y_end = yf + 2 * furnaces
  for y = y0, y_end - 1 do self:add("transport-belt", bx + 0.5, y + 0.5, S) end
  for y = yf, y_end - 1 do self:add("transport-belt", bx - 0.5, y + 0.5, S) end
  self.forbidden[K(bx, y_end)] = true
  self.forbidden[K(bx - 1, y_end)] = true
  for k = 0, pairs - 1 do
    local cy = y0 + 3 * k + 1.5
    self:add("electric-mining-drill", bx - 1.5, cy, E)
    self:add("electric-mining-drill", bx + 2.5, cy, W)
  end
  local y = y0 + 1
  while pairs > 0 do
    self:add(kit.pole, bx - 3.5, y + 0.5)
    self:add(kit.pole, bx + 4.5, y + 0.5)
    if y >= yf - 5 then break end
    y = y + 6
  end
  for k = 0, furnaces - 1 do
    local top = yf + 2 * k
    self:add(kit.ins, bx + 1.5, top + 0.5, W)                     -- ore
    self:add("long-handed-inserter", bx + 1.5, top + 1.5, W)      -- coal from x = bx-1
    self:add(kit.furnace, bx + 3, top + 1)
    self:add(kit.ins, bx + 4.5, top + 0.5, W)                     -- plates out
    if k % 2 == 0 then self:add(kit.pole, bx + 4.5, top + 1.5) end
  end
  for yy = yf, y_end - 1 do self:add("transport-belt", bx + 5.5, yy + 0.5, S) end
  self.notes[#self.notes + 1] = string.format("%s: %d drills at x=%d y=%d, %d %s (coal by long-handed inserters)",
                                              ore, 2 * pairs, bx, y0, furnaces, kit.furnace)
  -- the coal belt (x = bx-1) may continue past the last furnace to the next coal consumer
  local cport = self:reserve({bx - 2, yf, E}, 2)
  cport.chain_out = {bx - 1, y_end}
  return {bx + 5, y_end}, cport
end

-- one-sided drill column + coal-fuelled 2x2 furnaces. Returns plate out tile and the coal port.
function Plan:place_coal_column(ore, bx, y0, drills, furnaces, kit)
  local yf = y0 + 3 * drills
  local y_end = yf + 2 * furnaces
  for y = y0, y_end - 1 do self:add("transport-belt", bx + 0.5, y + 0.5, S) end
  self.forbidden[K(bx, y_end)] = true
  for k = 0, drills - 1 do self:add("electric-mining-drill", bx + 2.5, y0 + 3 * k + 1.5, W) end
  local y = y0 + 1
  while drills > 0 do
    self:add(kit.pole, bx - 0.5, y + 0.5)
    if y >= yf - 5 then break end
    y = y + 5
  end
  for k = 0, furnaces - 1 do
    local top = yf + 2 * k
    self:add(kit.ins, bx + 1.5, top + 0.5, W)               -- ore + coal from the belt
    self:add(kit.furnace, bx + 3, top + 1)
    self:add(kit.ins, bx + 4.5, top + 0.5, W)               -- plates out
    if k % 2 == 0 then
      self:add(kit.pole, bx + 1.5, top + 1.5)
      self:add(kit.pole, bx + 4.5, top + 1.5)
    end
  end
  for yy = yf, y_end - 1 do self:add("transport-belt", bx + 5.5, yy + 0.5, S) end
  self.notes[#self.notes + 1] = string.format("%s: %d drills at x=%d y=%d, %d %s", ore, drills, bx, y0, furnaces, kit.furnace)
  return {bx + 5, y_end}, self:reserve({bx - 1, yf, E}, 2)
end

-- both-sided drill column without furnaces (coal). Returns the out tile.
function Plan:place_mine_column(ore, bx, y0, pairs, kit)
  local yf = y0 + 3 * pairs
  for y = y0, yf - 1 do self:add("transport-belt", bx + 0.5, y + 0.5, S) end
  for k = 0, pairs - 1 do
    local cy = y0 + 3 * k + 1.5
    self:add("electric-mining-drill", bx - 1.5, cy, E)
    self:add("electric-mining-drill", bx + 2.5, cy, W)
  end
  local y = y0 + 1
  while true do
    self:add(kit.pole, bx - 3.5, y + 0.5)
    self:add(kit.pole, bx + 4.5, y + 0.5)
    if y >= yf - 5 then break end
    y = y + 6
  end
  self.notes[#self.notes + 1] = string.format("%s: %d drills at x=%d y=%d", ore, 2 * pairs, bx, y0)
  return {bx, yf}
end

function Plan:place_column(ore, bx, y0, pairs, furnaces)
  local yf = y0 + 3 * pairs
  local y_end = yf + 3 * furnaces
  for y = y0, y_end - 1 do self:add("transport-belt", bx + 0.5, y + 0.5, S) end
  self.forbidden[K(bx, y_end)] = true
  for k = 0, pairs - 1 do
    local cy = y0 + 3 * k + 1.5
    self:add("electric-mining-drill", bx - 1.5, cy, E)
    self:add("electric-mining-drill", bx + 2.5, cy, W)
  end
  local y = y0 + 1
  while pairs > 0 do
    self:add("medium-electric-pole", bx - 3.5, y + 0.5)
    self:add("medium-electric-pole", bx + 4.5, y + 0.5)
    if y >= yf - 5 then break end
    y = y + 6
  end
  for k = 0, furnaces - 1 do
    local top = yf + 3 * k
    self:add("medium-electric-pole", bx + 1.5, top + 0.5)
    self:add("fast-inserter", bx + 1.5, top + 1.5, W)
    self:add("electric-furnace", bx + 3.5, top + 1.5)
    self:add("medium-electric-pole", bx + 5.5, top + 0.5)
    self:add("fast-inserter", bx + 5.5, top + 1.5, W)
  end
  for yy = yf, y_end - 1 do self:add("transport-belt", bx + 6.5, yy + 0.5, S) end
  self.notes[#self.notes + 1] = string.format("%s: %d drills at x=%d y=%d, %d furnaces", ore, 2 * pairs, bx, y0, furnaces)
  return {bx + 6, y_end}
end

---------------------------------------------------------------------------- circuit block
function Plan:block_candidates(center, radius, block)
  local bw, bh = block.w + 4, block.h + 5
  local fx, fy = math.floor(center[1]), math.floor(center[2])
  local blocked = new_sat(self, fx - radius - 2, fy - radius - 2, fx + radius - 3 + bw, fy + radius - 3 + bh)
  local c = {}
  for dx = -radius, radius, 2 do
    for dy = -radius, radius, 2 do
      local cx, cy = fx + dx, fy + dy
      if blocked(cx - 2, cy - 2, bw, bh) == 0 then c[#c + 1] = {dx * dx + dy * dy, cx, cy} end
    end
  end
  table.sort(c, function(a, b)
    if a[1] ~= b[1] then return a[1] < b[1] end
    if a[2] ~= b[2] then return a[2] < b[2] end
    return a[3] < b[3]
  end)
  return c
end

-- returns {[ore] = {x, y, dir}} absolute input-port tiles
function Plan:place_block(block, cx, cy)
  for _, e in ipairs(block.entities) do
    self:add(e.name, cx + e.x, cy + e.y, e.dir, e.recipe)
  end
  local ports, port_tiles = {}, {}
  for _, p in ipairs(block.inputs) do
    ports[p.ore] = {cx + p.x, cy + p.y, p.dir}
    port_tiles[K(cx + p.x, cy + p.y)] = true
  end
  for _, t in ipairs(block.forbidden) do self.forbidden[K(cx + t[1], cy + t[2])] = true end
  for i = 0, block.w - 1 do
    for j = 0, block.h - 1 do
      local k = K(cx + i, cy + j)
      if not self.occ[k] and not port_tiles[k] then self.forbidden[k] = true end
    end
  end
  self.notes[#self.notes + 1] = string.format("%s block at (%d,%d) %dx%d, %d/min theoretical",
                                              block.product, cx, cy, block.w, block.h, block.rate_per_min)
  return ports
end

---------------------------------------------------------------------------- A* belt routing
local function less(a, b)
  if a[1] ~= b[1] then return a[1] < b[1] end
  if a[3] ~= b[3] then return a[3] < b[3] end
  return a[4] < b[4]
end

local function heap_push(h, f, node, x, y)
  h[#h + 1] = {f, node, x, y}
  local i = #h
  while i > 1 do
    local p = math.floor(i / 2)
    if not less(h[i], h[p]) then break end
    h[p], h[i] = h[i], h[p]
    i = p
  end
end

local function heap_pop(h)
  local top = h[1]
  local last = table.remove(h)
  if #h > 0 then
    h[1] = last
    local i = 1
    while true do
      local l, r, m = 2 * i, 2 * i + 1, i
      if l <= #h and less(h[l], h[m]) then m = l end
      if r <= #h and less(h[r], h[m]) then m = r end
      if m == i then break end
      h[m], h[i] = h[i], h[m]
      i = m
    end
  end
  return top
end

-- A* belt route over free tiles (4-neighbour). With tunnel = true it may also go underground: an
-- underground entrance on a straight stretch, then 1..4 tiles of anything, then the exit, which must
-- continue straight. Returns a list of {x, y[, ug = "input"|"output"]} from start to goal.
local UG_MAX = 5
function Plan:route(start, goal, limit, tunnel, margin)
  if not self:free_tile(start[1], start[2]) or not self:free_tile(goal[1], goal[2]) then return nil end
  limit = limit or 200000
  local sk, gk = K(start[1], start[2]), K(goal[1], goal[2])
  local dirs4 = {{1, 0}, {-1, 0}, {0, 1}, {0, -1}}
  margin = margin or 30
  local bx0, bx1 = math.min(start[1], goal[1]) - margin, math.max(start[1], goal[1]) + margin
  local by0, by1 = math.min(start[2], goal[2]) - margin, math.max(start[2], goal[2]) + margin
  local function inbox(x, y) return x >= bx0 and x <= bx1 and y >= by0 and y <= by1 end
  -- fast fail: if either end sits in a small closed pocket that does not contain the other end,
  -- A* would search the whole box for nothing (same result, much faster)
  for _, ab in ipairs({{goal, sk}, {start, gk}}) do
    local a, bkey = ab[1], ab[2]
    local seen, n, todo = {[K(a[1], a[2])] = true}, 1, {a}
    while #todo > 0 and n <= 600 do
      local t = table.remove(todo)
      for _, d in ipairs(dirs4) do
        for L = 1, tunnel and UG_MAX or 1 do
          local x, y = t[1] + d[1] * L, t[2] + d[2] * L
          local k = K(x, y)
          if not seen[k] and inbox(x, y) and self:free_tile(x, y) then
            seen[k] = true
            n = n + 1
            todo[#todo + 1] = {x, y}
          end
        end
      end
    end
    if #todo == 0 and n <= 600 and not seen[bkey] then return nil end
  end
  local came, g, pos, via = {[sk] = false}, {[sk] = 0}, {[sk] = start}, {}
  local open = {}
  heap_push(open, 0, sk, start[1], start[2])
  local seen = 1
  -- a tile reached by coming out of an underground is a different search state (it may only go
  -- straight on), so it gets its own key (negative) and does not block normal arrivals
  local function push(cur, nx, ny, cost, tun)
    local nk = K(nx, ny)
    if tun then nk = -nk end
    if came[nk] ~= nil then return end
    g[nk] = g[cur] + cost
    came[nk] = cur
    pos[nk] = {nx, ny}
    if tun then via[nk] = true end
    seen = seen + 1
    heap_push(open, g[nk] + math.abs(goal[1] - nx) + math.abs(goal[2] - ny), nk, nx, ny)
  end
  while #open > 0 and seen < limit do
    local cur = heap_pop(open)[2]
    if cur == gk then break end
    local p = pos[cur]
    local prev = came[cur] and pos[came[cur]]
    local din = prev and {(p[1] - prev[1]) / math.max(1, math.abs(p[1] - prev[1]) + math.abs(p[2] - prev[2])),
                          (p[2] - prev[2]) / math.max(1, math.abs(p[1] - prev[1]) + math.abs(p[2] - prev[2]))}
    for _, d in ipairs(dirs4) do
      local straight = din and din[1] == d[1] and din[2] == d[2]
      if not via[cur] or straight then                      -- after an underground exit: straight on
        local nx, ny = p[1] + d[1], p[2] + d[2]
        if inbox(nx, ny) and came[K(nx, ny)] == nil and self:free_tile(nx, ny) then
          push(cur, nx, ny, 1 + ((din and not straight) and 0.2 or 0))
        end
      end
      -- underground: cur becomes the entrance (entered straight, not the start, not an exit itself)
      if tunnel and straight and not via[cur] and cur ~= sk then
        local axis = d[1] ~= 0 and "h" or "v"
        if not self.ug_axis[K(p[1], p[2])] or self.ug_axis[K(p[1], p[2])] ~= axis then
          for L = 2, UG_MAX do
            local nx, ny = p[1] + d[1] * L, p[2] + d[2] * L
            local nk = K(nx, ny)
            if self.ug_axis[nk] == axis then break end
            local clash = false
            for j = 1, L - 1 do
              if self.ug_axis[K(p[1] + d[1] * j, p[2] + d[2] * j)] == axis then clash = true break end
            end
            if clash then break end
            if nk ~= gk and inbox(nx, ny) and came[-nk] == nil and self:free_tile(nx, ny) then
              push(cur, nx, ny, L + 3, true)
            end
          end
        end
      end
    end
  end
  if came[gk] == nil then return nil end
  local path, k = {}, gk
  while k do
    local t = {pos[k][1], pos[k][2]}
    if via[k] then t.ug = "output" end
    table.insert(path, 1, t)
    k = came[k]
  end
  for i = 2, #path do
    if path[i].ug == "output" then path[i - 1].ug = "input" end
  end
  -- an underground exit may land on a tile the path already crossed: retry above ground
  local seen_t = {}
  for _, t in ipairs(path) do
    local k = K(t[1], t[2])
    if seen_t[k] then return tunnel and self:route(start, goal, limit, false, margin) or nil end
    seen_t[k] = true
  end
  return path
end

function Plan:lay_belt(path, last_dir)
  local function dir_to(a, b)
    local dx, dy = b[1] - a[1], b[2] - a[2]
    if dx > 0 then return E elseif dx < 0 then return W elseif dy > 0 then return S else return N end
  end
  for i, t in ipairs(path) do
    local d = last_dir
    if i < #path then d = dir_to(t, path[i + 1]) end
    if t.ug == "output" then d = dir_to(path[i - 1], t) end
    if t.ug then
      local idx = self:add("underground-belt", t[1] + 0.5, t[2] + 0.5, d)
      self.ents[idx].ug = t.ug
      if t.ug == "input" then
        local o = path[i + 1]
        local axis = (o[1] ~= t[1]) and "h" or "v"
        local sx = o[1] > t[1] and 1 or (o[1] < t[1] and -1 or 0)
        local sy = o[2] > t[2] and 1 or (o[2] < t[2] and -1 or 0)
        local x, y = t[1], t[2]
        while true do
          self.ug_axis[K(x, y)] = axis
          if x == o[1] and y == o[2] then break end
          x, y = x + sx, y + sy
        end
      end
    else
      self:add("transport-belt", t[1] + 0.5, t[2] + 0.5, d)
    end
  end
  for i = 1, #path, 7 do
    local x, y = path[i][1], path[i][2]
    for _, o in ipairs({{0, -1}, {0, 1}, {-1, 0}, {1, 0}, {1, 1}, {-1, -1}}) do
      if self:can(self.pole, x + o[1] + 0.5, y + o[2] + 0.5) then
        self:add(self.pole, x + o[1] + 0.5, y + o[2] + 0.5)
        break
      end
    end
  end
end

---------------------------------------------------------------------------- power
local LOAD_KW = {["underground-belt"] = 0, splitter = 0, ["electric-mining-drill"] = 90, ["electric-furnace"] = 180, ["assembling-machine-2"] = 150,
                 ["fast-inserter"] = 15, ["assembling-machine-1"] = 75, ["inserter"] = 13, ["offshore-pump"] = 0, ["long-handed-inserter"] = 20}

function Plan:load_kw()
  local s = 0
  for _, e in ipairs(self.ents) do s = s + (LOAD_KW[e.name] or 0) end
  return s
end

function Plan:solar_field(near)
  local load = self:load_kw() * 1.15
  local panels = math.ceil(load / 42)
  local accus = math.ceil(panels * 0.84)
  local cells = math.max(math.ceil(panels / 18), math.ceil(accus / 14))
  local cols = math.max(1, round(math.sqrt(cells)))
  local rows = math.ceil(cells / cols)
  local Wd, Hd = 18 * cols, 18 * rows
  local cands = {}
  for dx = -90, 90, 3 do
    for dy = -90, 90, 3 do cands[#cands + 1] = {dx * dx + dy * dy, near[1] + dx, near[2] + dy, #cands} end
  end
  table.sort(cands, function(a, b) if a[1] ~= b[1] then return a[1] < b[1] end return a[4] < b[4] end)
  local nx0, ny0 = math.floor(near[1]), math.floor(near[2])
  local blocked = new_sat(self, nx0 - 91, ny0 - 91, nx0 + 90 + Wd, ny0 + 90 + Hd)
  local x0, y0
  for _, c in ipairs(cands) do
    if blocked(math.floor(c[2]) - 1, math.floor(c[3]) - 1, Wd + 2, Hd + 2) == 0 then
      x0, y0 = math.floor(c[2]), math.floor(c[3])
      break
    end
  end
  if not x0 then fail("no room for a " .. Wd .. "x" .. Hd .. " solar field") end
  local lp, la = panels, accus
  for c = 0, cells - 1 do
    local ox, oy = x0 + 18 * (c % cols), y0 + 18 * math.floor(c / cols)
    self:add("substation", ox + 9, oy + 9)
    for i = 0, 5 do
      for j = 0, 5 do
        if not ((i == 2 or i == 3) and (j == 2 or j == 3)) then
          local sx, sy = ox + 3 * i, oy + 3 * j
          if lp > 0 and (la == 0 or lp >= la * 18 / 14) then
            self:add("solar-panel", sx + 1.5, sy + 1.5); lp = lp - 1
          elseif la > 0 then
            self:add("accumulator", sx + 1, sy + 1); la = la - 1
          end
        end
      end
    end
  end
  self.notes[#self.notes + 1] = string.format("solar field at (%d,%d): %d panels, %d accumulators (load ~%d kW)",
                                              x0, y0, panels, accus, math.floor(load))
end

---------------------------------------------------------------------------- steam power
local STEP = {[N] = {0, -1}, [E] = {1, 0}, [S] = {0, 1}, [W] = {-1, 0}}

-- tile a placed offshore pump feeds (from the prototype's pipe connection; falls back to "away from
-- the water side" if the prototype data is not readable)
local function pump_output(x, y, dir)
  local ok, out = pcall(function()
    local fb = prototypes.entity["offshore-pump"].fluidbox_prototypes[1]
    local pc = fb.pipe_connections[1]
    local p = pc.positions[dir / 4 + 1]
    local d = (pc.direction + dir) % 16
    return {math.floor(x + p.x) + STEP[d][1], math.floor(y + p.y) + STEP[d][2]}
  end)
  if ok and out then return out end
  local back = STEP[(dir + 8) % 16]
  return {math.floor(x) + back[1], math.floor(y) + back[2]}
end
M.pump_output = pump_output

-- boilers in a row (water passes through), two steam engines north of each, burner inserters
-- feeding coal from a belt south of them. Local origin = top-left of the northern engines.
function Plan:place_steam_block(ox, oy, B, kit, water_east)
  for i = 0, B - 1 do
    local X = ox + 4 * i
    self:add("steam-engine", X + 1.5, oy + 2.5, N)
    self:add("steam-engine", X + 1.5, oy + 7.5, N)
    self:add("boiler", X + 1.5, oy + 11, N)
    self:add("burner-inserter", X + 1.5, oy + 12.5, S)
    self:add(kit.pole, X + 3.5, oy + 2.5)
    self:add(kit.pole, X + 3.5, oy + 7.5)
    if i < B - 1 then self:add("pipe", X + 3.5, oy + 11.5) end
    self.forbidden[K(X + 1, oy - 1)] = true
  end
  for x = 0, 4 * B - 2 do self:add("transport-belt", ox + x + 0.5, oy + 13.5, E) end
  -- water enters at whichever end of the boiler row faces the pump; coal always from the west
  local water_port = water_east and {ox + 4 * B - 1, oy + 11} or {ox - 1, oy + 11}
  local coal_port = {ox - 1, oy + 13, E}
  self.forbidden[K(ox + 4 * B - 1, oy + 13)] = true
  if water_east then self.forbidden[K(ox - 1, oy + 11)] = true else self.forbidden[K(ox + 4 * B - 1, oy + 11)] = true end
  for x = ox - 1, ox + 4 * B - 1 do
    for y = oy - 1, oy + 13 do
      local k = K(x, y)
      if not self.occ[k] and not (x == water_port[1] and y == water_port[2])
         and not (x == coal_port[1] and y == coal_port[2]) then self.forbidden[k] = true end
    end
  end
  return water_port, coal_port
end

function Plan:steam_power(near, kit)
  local load = self:load_kw() * 1.25
  local B = math.max(1, math.ceil(load / 1800))
  local sc = self.sc
  if not sc.can_place then fail("cannot check offshore pump placement") end
  -- offshore pump candidates on the shore, nearest to the factory first
  local cands, seen = {}, {}
  for _, w in ipairs(sc.water) do
    local dd = (w[1] - near[1]) ^ 2 + (w[2] - near[2]) ^ 2
    if dd < 200 * 200 then
      for _, st in pairs(STEP) do
        local x, y = w[1] + st[1], w[2] + st[2]
        local k = K(x, y)
        if not seen[k] and not sc.blocked[k] then
          seen[k] = true
          cands[#cands + 1] = {dd, x, y}
        end
      end
    end
  end
  if #cands == 0 then fail(#sc.water == 0 and "no water within the scanned area for steam power"
                             or "no shore within 200 tiles of the factory for steam power") end
  table.sort(cands, function(p, q)
    if p[1] ~= q[1] then return p[1] < q[1] end
    if p[2] ~= q[2] then return p[2] < q[2] end
    return p[3] < q[3]
  end)
  local W4, H = 4 * B + 1, 16
  local tried = 0
  for _, c in ipairs(cands) do
    if tried >= 8 then break end
    for _, dir in ipairs({N, E, S, W}) do
      local px, py = c[2] + 0.5, c[3] + 0.5
      if self:free_tile(c[2], c[3]) and sc.can_place("offshore-pump", px, py, dir) then
        local out = pump_output(px, py, dir)
        if self:free_tile(out[1], out[2]) then
          tried = tried + 1
          local snap = self:snapshot()
          local ok, err = pcall(function()
            self:add("offshore-pump", px, py, dir)
            self.forbidden[K(out[1], out[2])] = nil
            local blocked = new_sat(self, out[1] - 30 - W4, out[2] - 30 - H, out[1] + 30 + W4, out[2] + 30 + H)
            local sites = {}
            for dx = -28, 28, 2 do
              for dy = -28, 28, 2 do
                local ox, oy = out[1] + dx, out[2] + dy
                if blocked(ox - 2, oy - 2, W4 + 2, H + 2) == 0 then sites[#sites + 1] = {dx * dx + dy * dy, ox, oy} end
              end
            end
            table.sort(sites, function(p, q)
              if p[1] ~= q[1] then return p[1] < q[1] end
              if p[2] ~= q[2] then return p[2] < q[2] end
              return p[3] < q[3]
            end)
            for si = 1, math.min(#sites, 8) do
              local snap2 = self:snapshot()
              local ok2, err2 = pcall(function()
                local wport, cport = self:place_steam_block(sites[si][2], sites[si][3], B, kit,
                                                            out[1] > sites[si][2] + 2 * B)
                -- keep the coal belt's way in open while the pipe is routed
                local keep = {{cport[1], cport[2]}, {cport[1] - 1, cport[2]}, {cport[1], cport[2] + 1},
                              {cport[1] - 1, cport[2] + 1}, {cport[1] - 2, cport[2]}}
                local was = {}
                for i, t in ipairs(keep) do was[i] = self.forbidden[K(t[1], t[2])]; self.forbidden[K(t[1], t[2])] = true end
                local path = self:route(out, wport)
                for i, t in ipairs(keep) do self.forbidden[K(t[1], t[2])] = was[i] end
                if not path then fail("no pipe path to the boilers") end
                for _, t in ipairs(path) do self:add("pipe", t[1] + 0.5, t[2] + 0.5) end
                self.steam = {coal_port = cport, boilers = B, at = {sites[si][2], sites[si][3]}, pipe = #path}
                self:coal_supply(cport, math.max(1, math.ceil(B * 0.45 - 1e-9)), kit, "boilers")
              end)
              if ok2 then return end
              if FDA_DEBUG then print("steam site", sites[si][2], sites[si][3], type(err2) == "table" and err2.msg or err2) end
              self:restore(snap2)
              if type(err2) ~= "table" or not err2.fda then error(err2) end
            end
            fail("no site for the boilers near the pump")
          end)
          if ok then
            self.notes[#self.notes + 1] = string.format("steam power: offshore pump at (%d,%d), %d boilers, %d steam engines, %d pipes",
                                                        c[2], c[3], B, 2 * B, self.steam.pipe)
            return self.steam
          end
          self:restore(snap)
          if type(err) ~= "table" or not err.fda then error(err) end
        end
      end
    end
  end
  fail("no usable shore for steam power within 200 tiles")
end

-- a coal mining column whose belt is routed to port {x, y, dir}
function Plan:coal_supply(port, pairs, kit, what)
  for _, k in ipairs(port.reserved or {}) do self.forbidden[k] = nil end
  local last = "?"
  for rank = 0, 3 do
    local snap = self:snapshot()
    local ok, err = pcall(function()
      local bx, y0 = self:find_site("coal", "mine", pairs, 0, rank, {port[1], port[2]})
      local out = self:place_mine_column("coal", bx, y0, pairs, kit)
      if FDA_DEBUG then
        local nb = {}
        for _, d in ipairs({{-1, 0}, {1, 0}, {0, -1}, {0, 1}}) do
          local k = K(out[1] + d[1], out[2] + d[2])
          nb[#nb + 1] = (self.occ[k] and self.ents[self.occ[k]].name) or self.sc.blocked[k] or (self.forbidden[k] and "forbidden") or "free"
        end
        print("  coal column", bx, y0, "out", out[1], out[2], "port", port[1], port[2], table.concat(nb, ","),
              self:free_tile(out[1], out[2]) and "outfree" or "OUT-NOT-FREE")
      end
      local path = self:route(out, {port[1], port[2]}, nil, self.tunnel)
                   or self:route(out, {port[1], port[2]}, nil, self.tunnel, 70)
      if FDA_DEBUG and not path then
        print("  coal route debug: notunnel", self:route(out, {port[1], port[2]}, nil, false) and "ok" or "nil",
              "biglimit", self:route(out, {port[1], port[2]}, 2000000, self.tunnel, 120) and "ok" or "nil", "tunnel", tostring(self.tunnel))
      end
      if not path then fail("no coal belt path to the " .. what) end
      self:lay_belt(path, port[3])
      self.notes[#self.notes + 1] = string.format("coal belt to the %s: %d tiles", what, #path)
    end)
    if ok then return end
    self:restore(snap)
    if type(err) ~= "table" or not err.fda then error(err) end
    if FDA_DEBUG then
      local nb = {}
      for _, d in ipairs({{-1, 0}, {1, 0}, {0, -1}, {0, 1}}) do
        local k = K(port[1] + d[1], port[2] + d[2])
        nb[#nb + 1] = (self.occ[k] and self.ents[self.occ[k]].name) or self.sc.blocked[k] or (self.forbidden[k] and "forbidden") or "free"
      end
      print("coal supply", what, rank, err.msg, port[1], port[2], table.concat(nb, ","))
      if rank == 0 and FDA_DEBUG == "map" then
        local ch = {["transport-belt"] = "=", ["underground-belt"] = "u", pipe = "p", boiler = "B", ["steam-engine"] = "E",
                    ["offshore-pump"] = "O", ["burner-inserter"] = "b", ["small-electric-pole"] = "+", ["electric-mining-drill"] = "D",
                    ["stone-furnace"] = "F", inserter = "i", ["assembling-machine-1"] = "A", ["iron-chest"] = "c"}
        for y = port[2] - 45, port[2] + 12 do
          local row = {}
          for x = port[1] - 30, port[1] + 25 do
            local k = K(x, y)
            local c = "."
            if self.occ[k] then c = ch[self.ents[self.occ[k]].name] or "?"
            elseif self.sc.blocked[k] then c = "~"
            elseif self.forbidden[k] then c = "x" end
            if x == port[1] and y == port[2] then c = "@" end
            row[#row + 1] = c
          end
          print(table.concat(row))
        end
      end
    end
    last = err.msg
  end
  fail(last)
end

-- Feed several coal ports from one coal column: the column feeds the first port, and every port
-- that has a chain_out (a coal belt running past long-handed inserters) passes coal on to the next.
-- Ports that cannot be chained get a coal column of their own. `ports` = {{port, what, demand}}.
function Plan:coal_network(ports, kit)
  local total = 0
  for _, p in ipairs(ports) do total = total + (p[3] or 0.1) end
  local chainable, single = {}, {}
  for _, p in ipairs(ports) do
    if p[1].chain_out then chainable[#chainable + 1] = p else single[#single + 1] = p end
  end
  if #chainable > 0 then
    -- nearest-neighbour order starting from the first port
    local order, left = {chainable[1]}, {}
    for i = 2, #chainable do left[#left + 1] = chainable[i] end
    while #left > 0 do
      local last = order[#order][1].chain_out
      local bi, bd = 1, math.huge
      for i, q in ipairs(left) do
        local d = math.abs(q[1][1] - last[1]) + math.abs(q[1][2] - last[2])
        if d < bd then bi, bd = i, d end
      end
      order[#order + 1] = table.remove(left, bi)
    end
    local need = 0
    for _, p in ipairs(order) do need = need + (p[3] or 0.1) end
    self:coal_supply(order[1][1], math.max(1, math.ceil(need * 1.2 - 1e-9)), kit, order[1][2])
    for i = 2, #order do
      local from = order[i - 1][1].chain_out
      local snap = self:snapshot()
      self.forbidden[K(from[1], from[2])] = nil
      local ok, err = pcall(function() self:connect(from, order[i][1], "coal to " .. order[i][2]) end)
      if ok then
        self.notes[#self.notes + 1] = "coal passed on to the " .. order[i][2]
      else
        self:restore(snap)
        if type(err) ~= "table" or not err.fda then error(err) end
        self:coal_supply(order[i][1], 1, kit, order[i][2])
      end
    end
  end
  for _, p in ipairs(single) do
    self:coal_supply(p[1], math.max(1, math.ceil((p[3] or 0.1) * 1.2 - 1e-9)), kit, p[2])
  end
end

---------------------------------------------------------------------------- wiring
function Plan:wires()
  local wires = {}
  for _ = 1, 60 do
    local poles = {}
    for i, e in ipairs(self.ents) do if REACH[e.name] then poles[#poles + 1] = i end end
    local parent = {}
    for _, i in ipairs(poles) do parent[i] = i end
    local function find(i)
      while parent[i] ~= i do parent[i] = parent[parent[i]]; i = parent[i] end
      return i
    end
    wires = {}
    for ai, a in ipairs(poles) do
      local ea = self.ents[a]
      local near = {}
      for bi = ai + 1, #poles do
        local b = poles[bi]
        local eb = self.ents[b]
        local d = math.sqrt((ea.x - eb.x) ^ 2 + (ea.y - eb.y) ^ 2)
        if d <= math.min(REACH[ea.name], REACH[eb.name]) then near[#near + 1] = {d, b} end
      end
      table.sort(near, function(p, q) if p[1] ~= q[1] then return p[1] < q[1] end return p[2] < q[2] end)
      for n = 1, math.min(5, #near) do
        wires[#wires + 1] = {a, near[n][2]}
        parent[find(a)] = find(near[n][2])
      end
    end
    local comps, groups = {}, {}
    for _, i in ipairs(poles) do
      local r = find(i)
      if not comps[r] then comps[r] = {}; groups[#groups + 1] = comps[r] end
      table.insert(comps[r], i)
    end
    if #groups <= 1 then
      self.notes[#self.notes + 1] = string.format("%d poles, %d wires, 1 network", #poles, #wires)
      return wires
    end
    local best
    for gi = 1, #groups do
      for gj = gi + 1, #groups do
        for _, a in ipairs(groups[gi]) do
          for _, b in ipairs(groups[gj]) do
            local ea, eb = self.ents[a], self.ents[b]
            local d = math.sqrt((ea.x - eb.x) ^ 2 + (ea.y - eb.y) ^ 2)
            if not best or d < best[1] then best = {d, a, b} end
          end
        end
      end
    end
    local ea, eb = self.ents[best[2]], self.ents[best[3]]
    -- bridge along a walkable path (around lakes and buildings); straight line only as a fallback
    local function near_free(e)
      for r = 1, 3 do
        for ox = -r, r do
          for oy = -r, r do
            local x, y = math.floor(e.x) + ox, math.floor(e.y) + oy
            if self:free_tile(x, y) then return {x, y} end
          end
        end
      end
    end
    local sa, sb = near_free(ea), near_free(eb)
    local path = sa and sb and self:route(sa, sb, 60000)
    if FDA_DEBUG then print("bridge", #groups, ea.x, ea.y, eb.x, eb.y, best[1], sa and "sa" or "-", sb and "sb" or "-", path and #path or "nopath") end
    local steps = math.ceil(best[1] / (REACH[self.pole] - 1))
    if path then
      local step = math.floor(REACH[self.pole]) - 2
      local last = {ea.x, ea.y}
      for i = 1, #path do
        local t = path[i]
        local px, py = t[1] + 0.5, t[2] + 0.5
        local far_next = i == #path or math.sqrt((path[i + 1][1] + 0.5 - last[1]) ^ 2 + (path[i + 1][2] + 0.5 - last[2]) ^ 2) > step
        if far_next and self:pole_ok(px, py) then
          self:add(self.pole, px, py)
          last = {px, py}
        end
      end
      steps = 0
    end
    for s = 1, steps - 1 do
      local tx = ea.x + (eb.x - ea.x) * s / steps
      local ty = ea.y + (eb.y - ea.y) * s / steps
      local placed = false
      for r = 0, 2 do
        for ox = -r, r do
          for oy = -r, r do
            local px, py = math.floor(tx) + ox + 0.5, math.floor(ty) + oy + 0.5
            if not placed and self:pole_ok(px, py) then
              self:add(self.pole, px, py)
              placed = true
            end
          end
        end
      end
    end
  end
  self.notes[#self.notes + 1] = "warning: pole networks could not all be joined"
  return wires
end

---------------------------------------------------------------------------- top level
M.products = {}                                -- product -> {tier -> items per minute}
for tier, t in pairs(BLOCKS) do
  for name, b in pairs(t) do
    M.products[name] = M.products[name] or {}
    M.products[name][tier] = b.rate_per_min
  end
end

-- recipes the product's block uses (all must be unlocked for the force, or its machines sit idle)
for tier, t in pairs(GRAPHS) do
  for name, g in pairs(t) do
    M.products[name] = M.products[name] or {}
    M.products[name][tier] = g.rate_per_min
  end
end

function M.recipes(product, tier)
  local seen, list = {}, {}
  local function scan_block(b)
    for _, e in ipairs((b or {entities = {}}).entities) do
      if e.recipe and not seen[e.recipe] then seen[e.recipe] = true; list[#list + 1] = e.recipe end
    end
  end
  scan_block(M.block(product, tier))
  local g = (GRAPHS[tier or "mid"] or {})[product]
  if g then
    for _, nd in pairs(g.nodes) do
      if nd.smelter then
        if not seen[nd.output] then seen[nd.output] = true; list[#list + 1] = nd.output end
      else scan_block(nd) end
    end
    for _, ed in ipairs(g.edges) do
      if ed.item and ed.item ~= "coal" and not seen[ed.item] then seen[ed.item] = true; list[#list + 1] = ed.item end
    end
  end
  return list
end

-- Equipment chosen from what the force has researched (control.lua builds it; defaults = verified
-- v0.2 mid-game set). tier: block design ("mid" AM2 + fast inserters, "early" AM1 + inserters);
-- furnace: electric-furnace | steel-furnace | stone-furnace; pole; ins (column inserters);
-- power: "steam" | "solar" | "none".
M.DEFAULT_KIT = {tier = "mid", furnace = "electric-furnace", pole = "medium-electric-pole", ins = "fast-inserter",
                 power = "solar"}
local FURNACE_SPEED = {["stone-furnace"] = 1 / 3.2, ["steel-furnace"] = 2 / 3.2, ["electric-furnace"] = 2 / 3.2}

function M.block(product, tier) return (BLOCKS[tier or "mid"] or {})[product] end

-- product: key of scripts/blocks.lua; opts: {kit = ..., solar = false (legacy: power none)}
function M.plan_factory(sc, product, opts)
  opts = opts or {}
  local kit = opts.kit or M.DEFAULT_KIT
  if opts.solar == false and not opts.kit then kit = setmetatable({power = "none"}, {__index = M.DEFAULT_KIT}) end
  local block = M.block(product or "electronic-circuit", kit.tier)
  if not block then return nil, "unknown product " .. tostring(product) end
  local coal_smelting = kit.furnace ~= "electric-furnace"
  local specs = {}
  for i, ore in ipairs({"iron-ore", "copper-ore"}) do
    local plate = ore == "iron-ore" and "iron-plate" or "copper-plate"
    if coal_smelting then
      local need = block.needs[plate]
      -- 20 % margin: coal-fuelled furnaces lose time to refuelling (v0.3b measured iron 15 % short)
      need = need * 1.2
      if kit.coal_feed == "long" then
        specs[i] = {ore, math.ceil(need / 1.0 - 1e-9), math.ceil(need / FURNACE_SPEED[kit.furnace] - 1e-9)}
      else
        specs[i] = {ore, math.ceil(need / 0.5 - 1e-9), math.ceil(need / FURNACE_SPEED[kit.furnace] - 1e-9)}
      end
    else
      specs[i] = {ore, block.mining[ore][1], block.mining[ore][2]}
    end
  end
  local last_err = "unknown"
  for attempt = 0, 1 do
    for rank = 0, 3 do
      for order = 0, 1 do
        local p = new_plan(sc)
        p.pole = kit.pole
        p.tunnel = kit.ug and true or false
        local ok, err = pcall(function()
          local outs, coal_ports = {}, {}
          local seq = order == 0 and {specs[1], specs[2]} or {specs[2], specs[1]}
          for k, s in ipairs(seq) do
            local r = k == 1 and rank or 0
            if coal_smelting then
              if kit.coal_feed == "long" then
                local bx, y0 = p:find_site(s[1], "coal2", s[2], s[3], r)
                outs[s[1]], coal_ports[s[1]] = p:place_coal2_column(s[1], bx, y0, s[2], s[3], kit)
              else
                local bx, y0 = p:find_site(s[1], "coal", s[2], s[3], r)
                outs[s[1]], coal_ports[s[1]] = p:place_coal_column(s[1], bx, y0, s[2], s[3], kit)
              end
            else
              outs[s[1]] = p:mining_smelting(s[1], s[2], s[3], r)
            end
          end
          local iron_out, copper_out = outs["iron-ore"], outs["copper-ore"]
          local mid = {(iron_out[1] + copper_out[1]) / 2, (iron_out[2] + copper_out[2]) / 2}
          local cands = p:block_candidates(mid, 70, block)
          local done = false
          for ci = attempt * 5 + 1, math.min(#cands, attempt * 5 + 40) do
            local c = cands[ci]
            local snap = p:snapshot()
            local okb, eb = pcall(function()
              local ports = p:place_block(block, c[2], c[3])
              -- route iron first, and if that walls off the copper port, copper first
              local last
              for _, seq in ipairs({{"iron-ore", "copper-ore"}, {"copper-ore", "iron-ore"}}) do
                local snap3 = p:snapshot()
                local okr, er = pcall(function()
                  local lens = {}
                  for _, ore in ipairs(seq) do
                    local g = ports[ore]
                    local path = p:route(outs[ore], {g[1], g[2]}, nil, p.tunnel)
                    if not path then fail("no " .. ore .. " belt path") end
                    p:lay_belt(path, g[3])
                    lens[ore] = #path
                  end
                  p.notes[#p.notes + 1] = string.format("belts: iron %d tiles, copper %d tiles", lens["iron-ore"], lens["copper-ore"])
                end)
                if okr then last = nil break end
                p:restore(snap3)
                if type(er) ~= "table" or not er.fda then error(er) end
                last = er.msg
              end
              if last then fail(last) end
              p.block_at = {c[2], c[3]}
            end)
            if okb then done = true break end
            p:restore(snap)
            if type(eb) ~= "table" or not eb.fda then error(eb) end
            last_err = eb.msg
          end
          if not done then fail("no block site with routable belts (" .. last_err .. ")") end
          if coal_smelting then
            p:coal_network({{coal_ports["iron-ore"], "iron furnaces", 0.08}, {coal_ports["copper-ore"], "copper furnaces", 0.08}}, kit)
          end
          if kit.power == "solar" then
            p:solar_field({p.block_at[1] + 5, p.block_at[2] + 5})
          elseif kit.power == "steam" then
            p:steam_power({p.block_at[1] + 5, p.block_at[2] + 5}, kit)
          end
          p.wire_list = p:wires()
          p.kit = kit
        end)
        if ok then return p end
        if type(err) == "table" and err.fda then
          last_err = err.msg
          if last_err:find("no water within the scanned", 1, true) or last_err:find("no coal within", 1, true) then return nil, last_err end
        else
          error(err)
        end
      end
    end
  end
  return nil, last_err
end

---------------------------------------------------------------------------- multi-block factories (v0.4)
local PLATE_ORE = {["iron-plate"] = "iron-ore", ["copper-plate"] = "copper-ore", ["stone-brick"] = "stone"}
local ORE_PER = {["stone-brick"] = 2}          -- ore per product
local SMELT_TIME = {["steel-plate"] = 16}      -- seconds at speed 1 (plates and bricks: 3.2)

function M.graph(product, tier) return (GRAPHS[tier or "mid"] or {})[product] end

-- a placed graph block: entities at (cx, cy); returns {ports by name (abs x, y, dir), out tile}
function Plan:place_gblock(block, cx, cy)
  for _, e in ipairs(block.entities) do self:add(e.name, cx + e.x, cy + e.y, e.dir, e.recipe) end
  local ports, port_tiles = {}, {}
  for _, p in ipairs(block.inputs) do
    ports[p.name] = {cx + p.x, cy + p.y, p.dir}
    port_tiles[K(cx + p.x, cy + p.y)] = true
  end
  -- keep a short approach open in front of every input port until its own belt is routed
  for _, p in ipairs(block.inputs) do
    local st = STEP[p.dir]
    local res = {}
    for d = 0, 3 do
      local x, y = cx + p.x - st[1] * d, cy + p.y - st[2] * d
      local k = K(x, y)
      if not self.occ[k] and (d == 0 or not self.forbidden[k]) and not self.sc.blocked[k] then
        self.forbidden[k] = true
        res[#res + 1] = k
      end
    end
    ports[p.name].reserved = res
  end
  local out = block.output and {cx + block.output.x, cy + block.output.y}
  if out then port_tiles[K(out[1], out[2])] = true end
  for _, t in ipairs(block.forbidden) do
    local k = K(cx + t[1], cy + t[2])
    if not port_tiles[k] then self.forbidden[k] = true end
  end
  for i = 0, block.w - 1 do
    for j = 0, block.h - 1 do
      local k = K(cx + i, cy + j)
      if not self.occ[k] and not port_tiles[k] then self.forbidden[k] = true end
    end
  end
  return ports, out
end

-- sites (top-left) for a w x h rectangle plus margin, nearest to `near` first
function Plan:rect_sites(near, w, h, radius, margin, step)
  margin, step = margin or 2, step or 2
  local fx, fy = math.floor(near[1]), math.floor(near[2])
  local blocked = new_sat(self, fx - radius - margin - w, fy - radius - margin - h,
                          fx + radius + margin + w, fy + radius + margin + h)
  local c = {}
  for dx = -radius, radius, step do
    for dy = -radius, radius, step do
      local cx, cy = fx + dx, fy + dy
      if blocked(cx - margin, cy - margin, w + 2 * margin, h + 2 * margin) == 0 then
        c[#c + 1] = {dx * dx + dy * dy, cx, cy}
      end
    end
  end
  table.sort(c, function(a, b)
    if a[1] ~= b[1] then return a[1] < b[1] end
    if a[2] ~= b[2] then return a[2] < b[2] end
    return a[3] < b[3]
  end)
  return c
end

-- debugging aid (offline tests): character map around a point
function Plan:dump(cx, cy, rx, ry, mark)
  local ch = {["transport-belt"] = "=", ["underground-belt"] = "u", pipe = "p", boiler = "B", ["steam-engine"] = "E",
              ["offshore-pump"] = "O", ["burner-inserter"] = "b", ["small-electric-pole"] = "+", ["medium-electric-pole"] = "+",
              ["electric-mining-drill"] = "D", ["stone-furnace"] = "F", ["steel-furnace"] = "F", ["electric-furnace"] = "F",
              inserter = "i", ["fast-inserter"] = "i", ["long-handed-inserter"] = "L", ["assembling-machine-1"] = "A",
              ["assembling-machine-2"] = "A", ["iron-chest"] = "c", ["solar-panel"] = "S", accumulator = "a", substation = "#"}
  for y = cy - ry, cy + ry do
    local row = {}
    for x = cx - rx, cx + rx do
      local k = K(x, y)
      local c = "."
      if self.occ[k] then c = ch[self.ents[self.occ[k]].name] or "?"
      elseif self.sc.blocked[k] then c = "~"
      elseif self.forbidden[k] then c = "x" end
      for _, m in ipairs(mark or {}) do if m[1] == x and m[2] == y then c = m[3] end end
      row[#row + 1] = c
    end
    print(table.concat(row))
  end
end

-- route a belt from tile `from` into port {x, y, dir}
function Plan:connect(from, port, what)
  for _, k in ipairs(port.reserved or {}) do self.forbidden[k] = nil end
  local path = self:route(from, {port[1], port[2]}, nil, self.tunnel)
             or self:route(from, {port[1], port[2]}, nil, self.tunnel, 70)
  if not path then
    if FDA_DEBUG == "map" and not self.dumped then
      self.dumped = true
      local function st(x, y)
        local k = K(x, y)
        return (self.occ[k] and self.ents[self.occ[k]].name) or self.sc.blocked[k] or (self.forbidden[k] and "forb") or "free"
      end
      print("NO PATH", what, from[1], from[2], "->", port[1], port[2], "start", st(from[1], from[2]), "goal", st(port[1], port[2]),
            "goalW", st(port[1] - 1, port[2]), "goalN", st(port[1], port[2] - 1), "goalS", st(port[1], port[2] + 1))
      self:dump(port[1], port[2], 30, 14, {{port[1], port[2], "@"}})
      print("-- around the source")
      self:dump(from[1], from[2], 20, 8, {{from[1], from[2], "S"}})
    end
    fail("no belt path for " .. what)
  end
  self:lay_belt(path, port[3])
  return #path
end

-- furnaces fed by a plate belt (steel): a zero-drill column of the kit's kind; returns in port, out tile
function Plan:place_smelter(node, near, kit, port, what)
  local speed = FURNACE_SPEED[kit.furnace] * 3.2 / (SMELT_TIME[node.output] or 3.2)
  local f = math.ceil(node.rate * 1.2 / speed - 1e-9)
  local kind = kit.furnace == "electric-furnace" and "electric" or (kit.coal_feed == "long" and "coal2" or "coal")
  local x0r, x1r, y1r = column_rect(kind, 0, 0, 0, f)
  local w, h = x1r - x0r + 1, y1r + 2
  local sites = self:rect_sites(near, w, h, 40, 1, 2)
  for si = 1, math.min(#sites, 15) do
    local c = sites[si]
    local bx, y0 = c[2] - x0r, c[3] + 1
    local snap = self:snapshot()
    local ok, err = pcall(function()
      local out, coal
      if kind == "electric" then out = self:place_column(node.output, bx, y0, 0, f)
      elseif kind == "coal2" then out, coal = self:place_coal2_column(node.output, bx, y0, 0, f, kit)
      else out, coal = self:place_coal_column(node.output, bx, y0, 0, f, kit) end
      local inport = {bx, y0 - 1, S, reserved = {}}
      for d = 1, 4 do                         -- the plate belt arrives from the north: keep it open
        local k = K(bx, y0 - d)
        if not self.occ[k] and not self.sc.blocked[k] then
          self.forbidden[k] = true
          inport.reserved[#inport.reserved + 1] = k
        end
      end
      self.smelted = {port = inport, out = out, coal = coal}
      if port then self:connect(out, port, what) end
    end)
    if ok then return self.smelted end
    self:restore(snap)
    if type(err) ~= "table" or not err.fda then error(err) end
  end
  fail("no room for the " .. node.output .. " furnaces")
end

-- an ore column (plates, bricks) for `rate` items/s near `near`; returns its out tile
function Plan:make_column(item, rate, near, rank, kit, coal_ports)
  local ore = PLATE_ORE[item]
  local ore_rate = rate * (ORE_PER[item] or 1)
  local out, coal
  local f = math.ceil(rate / FURNACE_SPEED[kit.furnace] - 1e-9)
  if kit.furnace == "electric-furnace" then
    local pairs_ = math.ceil(ore_rate - 1e-9)
    local bx, y0 = self:find_site(ore, "electric", pairs_, f, rank, near)
    out = self:place_column(ore, bx, y0, pairs_, f)
  elseif kit.coal_feed == "long" then
    local pairs_ = math.ceil(ore_rate - 1e-9)
    local bx, y0 = self:find_site(ore, "coal2", pairs_, f, rank, near)
    out, coal = self:place_coal2_column(ore, bx, y0, pairs_, f, kit)
  else
    local drills = math.ceil(ore_rate / 0.5 - 1e-9)
    local bx, y0 = self:find_site(ore, "coal", drills, f, rank, near)
    out, coal = self:place_coal_column(ore, bx, y0, drills, f, kit)
  end
  if coal then coal_ports[#coal_ports + 1] = {coal, ore} end
  return out
end

-- raw source for one edge: its own column (or coal column), routed into `port`
function Plan:raw_source(edge, port, kit, coal_ports)
  local item, rate = edge.item, edge.rate * 1.2
  if item == "coal" then
    self:coal_supply(port, math.max(1, math.ceil(rate - 1e-9)), kit, edge.to .. " (coal)")
    return
  end
  local last = "?"
  for rank = 0, 3 do
    local snap = self:snapshot()
    local n_coal = #coal_ports
    local ok, err = pcall(function()
      local out = self:make_column(item, rate, {port[1], port[2]}, rank, kit, coal_ports)
      self:connect(out, port, item .. " to " .. edge.to)
    end)
    if ok then return end
    self:restore(snap)
    for i = #coal_ports, n_coal + 1, -1 do coal_ports[i] = nil end
    if type(err) ~= "table" or not err.fda then error(err) end
    last = err.msg
  end
  fail(last)
end

-- splitter hub with k outputs (k >= 2): a chain of splitters facing east. Local (0,0) is the entry
-- tile (the trunk belt's last tile); splitter i sits at x = 1+2i, rows i..i+1; the upper output of
-- every splitter but the last, and both outputs of the last, lead to consumers.
function Plan:place_hub(k, near)
  local w, h = 2 * k - 1, k
  for _, c in ipairs(self:rect_sites(near, w + 2, h + 2, 30, 1, 1)) do
    local ox, oy = c[2] + 1, c[3] + 1
    local snap = self:snapshot()
    local ok, res = pcall(function()
      local outs = {}
      for i = 0, k - 2 do
        self:add("splitter", ox + 1 + 2 * i + 0.5, oy + i + 1, E)
        if i < k - 2 then
          self:add("transport-belt", ox + 2 + 2 * i + 0.5, oy + i + 1.5, E)
          outs[#outs + 1] = {ox + 2 + 2 * i, oy + i}
        else
          outs[#outs + 1] = {ox + 2 + 2 * i, oy + i}
          outs[#outs + 1] = {ox + 2 + 2 * i, oy + i + 1}
        end
      end
      local keep = {[K(ox, oy)] = true}
      for _, o in ipairs(outs) do keep[K(o[1], o[2])] = true end
      for x = ox, ox + w - 1 do
        for y = oy, oy + h - 1 do
          local kk = K(x, y)
          if not self.occ[kk] and not keep[kk] then self.forbidden[kk] = true end
        end
      end
      for _, o in ipairs(outs) do self.forbidden[K(o[1], o[2])] = true end   -- reserved until routed
      return {entry = self:reserve({ox, oy, E}, 2), outs = outs}
    end)
    if ok then return res end
    self:restore(snap)
    if type(res) ~= "table" or not res.fda then error(res) end
  end
  fail("no room for a splitter hub")
end

-- one column for several edges of the same item, split to each consumer through a splitter hub
function Plan:shared_source(group, kit, coal_ports)
  local item = group[1][1].item
  local total, cx, cy = 0, 0, 0
  for _, g in ipairs(group) do
    total = total + g[1].rate
    cx, cy = cx + g[2][1], cy + g[2][2]
  end
  cx, cy = cx / #group, cy / #group
  -- upper hub outputs feed the consumers that lie further north
  table.sort(group, function(a, b) return a[2][2] < b[2][2] end)
  local last = "?"
  for rank = 0, 2 do
    local snap = self:snapshot()
    local n_coal = #coal_ports
    local ok, err = pcall(function()
      local out = self:make_column(item, total * 1.2, {cx, cy}, rank, kit, coal_ports)
      local hub = self:place_hub(#group, {(cx * 2 + out[1]) / 3, (cy * 2 + out[2]) / 3})
      self:connect(out, hub.entry, item .. " trunk")
      -- try every assignment of hub outputs to consumers (k <= 4 -> at most 24)
      local perms = {}
      local function permute(arr, n)
        if n <= 1 then local c = {} for i, v in ipairs(arr) do c[i] = v end perms[#perms + 1] = c return end
        for i = 1, n do
          arr[i], arr[n] = arr[n], arr[i]
          permute(arr, n - 1)
          arr[i], arr[n] = arr[n], arr[i]
        end
      end
      local idx = {}
      for i = 1, #group do idx[i] = i end
      permute(idx, #group)
      local routed, why = false, "?"
      for _, perm in ipairs(perms) do
        local snap2 = self:snapshot()
        local okp, ep = pcall(function()
          for i, gi in ipairs(perm) do
            local o, g = hub.outs[i], group[gi]
            self.forbidden[K(o[1], o[2])] = nil
            self:connect(o, g[2], item .. " to " .. g[1].to)
          end
        end)
        if okp then routed = true break end
        self:restore(snap2)
        if type(ep) ~= "table" or not ep.fda then error(ep) end
        why = ep.msg
      end
      if not routed then fail(why) end
      self.notes[#self.notes + 1] = string.format("%s: one column (%.2f/s) split to %d blocks", item, total, #group)
    end)
    if ok then return true end
    self:restore(snap)
    for i = #coal_ports, n_coal + 1, -1 do coal_ports[i] = nil end
    if type(err) ~= "table" or not err.fda then error(err) end
    last = err.msg
  end
  return false, last
end

function M.plan_graph(sc, graph, kit)
  local last_err = "unknown"
  local final = graph.nodes.final
  local c0 = {sc.center.x, sc.center.y}
  local probe = new_plan(sc)
  local finals = probe:rect_sites(c0, final.w + 4, final.h + 4, 60, 2, 4)
  for fi = 1, math.min(#finals, 12) do
    local p = new_plan(sc)
    p.pole = kit.pole
    p.tunnel = kit.ug and true or false
    local ok, err = pcall(function()
      local placed = {}          -- node id -> {ports, out}
      local fx, fy = finals[fi][2] + 2, finals[fi][3] + 2
      local ports = p:place_gblock(final, fx, fy)
      placed.final = {ports = ports}
      p.block_at = {fx, fy}
      p.notes[#p.notes + 1] = string.format("%s final block at (%d,%d)", graph.product, fx, fy)
      local coal_ports, raws = {}, {}
      for _, edge in ipairs(graph.edges) do
        local target = placed[edge.to]
        if not target then fail("graph order: " .. edge.to .. " not placed before its inputs") end
        local port = target.ports[edge.port]
        if edge.from == "raw" then
          raws[#raws + 1] = {edge, port}
        else
          local node = graph.nodes[edge.from]
          local done, last = false, "?"
          if node.smelter then
            local snap = p:snapshot()
            local okS, eS = pcall(function()
              local sm = p:place_smelter(node, {port[1] - 8, port[2] - 8}, kit, port, node.output .. " to " .. edge.to)
              if sm.coal then coal_ports[#coal_ports + 1] = {sm.coal, node.output} end
              placed[edge.from] = {ports = {["in"] = sm.port}}
            end)
            if okS then done = true else
              p:restore(snap)
              if type(eS) ~= "table" or not eS.fda then error(eS) end
              last = eS.msg
            end
          else
            local sites = p:rect_sites({port[1] - node.w - 4, port[2] - 2}, node.w + 4, node.h + 4, 40, 3, 2)
            for si = 1, math.min(#sites, 15) do
              local snap = p:snapshot()
              local okB, eB = pcall(function()
                local bx, by = sites[si][2] + 2, sites[si][3] + 2
                local ports_b, out = p:place_gblock(node, bx, by)
                p:connect(out, port, edge.from .. " to " .. edge.to)
                placed[edge.from] = {ports = ports_b}
                p.notes[#p.notes + 1] = string.format("%s block (%d machines) at (%d,%d)", node.product, node.machines, bx, by)
              end)
              if okB then done = true break end
              p:restore(snap)
              if type(eB) ~= "table" or not eB.fda then error(eB) end
              last = eB.msg
            end
          end
          if not done then fail(edge.from .. ": " .. last) end
        end
      end
      -- raw materials: one shared column per item when splitters are available
      local groups, order = {}, {}
      for _, r in ipairs(raws) do
        local it = r[1].item
        if not groups[it] then groups[it] = {}; order[#order + 1] = it end
        table.insert(groups[it], r)
      end
      table.sort(order, function(a, b) return #groups[a] > #groups[b] end)
      for _, it in ipairs(order) do
        local grp = groups[it]
        local shared = false
        local why
        if #grp >= 2 and kit.split and it ~= "coal" then shared, why = p:shared_source(grp, kit, coal_ports) end
        if FDA_DEBUG and #grp >= 2 and not shared then print("shared source failed", it, why) end
        if not shared then
          for _, r in ipairs(grp) do p:raw_source(r[1], r[2], kit, coal_ports) end
        end
      end
      local net = {}
      for _, cp in ipairs(coal_ports) do net[#net + 1] = {cp[1], cp[2] .. " furnaces", 0.08} end
      if #net > 0 then p:coal_network(net, kit) end
      if kit.power == "solar" then
        p:solar_field({p.block_at[1] + 5, p.block_at[2] + 5})
      elseif kit.power == "steam" then
        p:steam_power({p.block_at[1] + 5, p.block_at[2] + 5}, kit)
      end
      p.wire_list = p:wires()
      p.kit = kit
    end)
    if ok then return p end
    if type(err) == "table" and err.fda then last_err = err.msg else error(err) end
  end
  return nil, last_err
end

function M.plan_circuit_factory(sc, opts) return M.plan_factory(sc, "electronic-circuit", opts) end

return M
