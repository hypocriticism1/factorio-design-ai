-- In-game port of factorio_design.sim.planner (Python), validated on 5 random maps in Factorio 2.1.25.
-- Plans, around a centre point: an iron and a copper mining column (drills on ore, belt between them),
-- each continuing into a smelting column (inserter -> electric furnace -> inserter -> belt), the
-- electronic-circuit block, A*-routed plate belts, an optional solar + accumulator field, and the
-- electric pole network. The result is a list of entities; apply.lua places them.
local BLOCKS = require("scripts.blocks")
local GRAPHS = require("scripts.graphs")
local RAILS = require("scripts.rails")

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
local scan_area
function M.scan(surface, center, radius, force)
  local area = {{center.x - radius, center.y - radius}, {center.x + radius, center.y + radius}}
  local sc = {ore = {}, ore_box = {}, blocked = {}, center = {x = math.floor(center.x), y = math.floor(center.y)},
              radius = radius, removable = 0, enemies = 0, water = {}, res = {}, wells = {}}
  -- the game decides where an offshore pump may stand; the plan only asks
  sc.can_place = function(name, x, y, dir)
    return surface.can_place_entity{name = name, position = {x, y}, direction = dir, force = force or "player",
                                    build_check_type = defines.build_check_type.manual}
  end
  scan_area(sc, surface, area)
  return sc
end

-- Oil is rarely near the ores. When the scanned wells give less than `need` crude oil/s, find the
-- nearest wells in the generated map (up to max_r tiles away) until they do, and scan the strip
-- between the base and them too, so the crude pipeline can be planned around water and cliffs.
-- Returns the distance to the farthest well used, or nil when the map has no oil.
local function well_rate(amount) return 10 * amount / 300000 end
function M.scan_oil(sc, surface, max_r, need)
  need = (need or 0) * 1.2
  local have = 0
  for _, w in ipairs(sc.wells) do have = have + well_rate(w.amount) end
  if have >= need and #sc.wells > 0 then return 0 end
  local c = sc.center
  local all = {}
  for _, w in pairs(surface.find_entities_filtered{name = "crude-oil",
                    area = {{c.x - max_r, c.y - max_r}, {c.x + max_r, c.y + max_r}}}) do
    all[#all + 1] = {math.abs(w.position.x - c.x) + math.abs(w.position.y - c.y), w.position.x, w.position.y, w.amount}
  end
  if #all == 0 then return nil end
  table.sort(all, function(a, b) return a[1] < b[1] end)
  local x0, y0, x1, y1, got, far = c.x, c.y, c.x, c.y, 0, 0
  for i = 1, math.min(#all, 10) do
    local w = all[i]
    x0, y0, x1, y1 = math.min(x0, w[2]), math.min(y0, w[3]), math.max(x1, w[2]), math.max(y1, w[3])
    got, far = got + well_rate(w[4]), w[1]
    if got >= need then break end
  end
  local m = 60
  scan_area(sc, surface, {{x0 - m, y0 - m}, {x1 + m, y1 + m}})
  return far
end

scan_area = function(sc, surface, area)
  for _, e in pairs(surface.find_entities_filtered{area = area, type = "resource"}) do
    local n = e.name
    local rk = K(math.floor(e.position.x), math.floor(e.position.y))
    local again = sc.res[rk] ~= nil   -- overlapping scans
    sc.res[rk] = n   -- every resource: drills mine them all
    if n == "crude-oil" and not again then sc.wells[#sc.wells + 1] = {x = e.position.x, y = e.position.y, amount = e.amount} end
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
    local again = sc.blocked[k] == "water"
    sc.blocked[k] = "water"
    if not again and t.name ~= "out-of-map" then sc.water[#sc.water + 1] = {t.position.x, t.position.y} end
  end
  local function block_box(bb, why, m)
    m = m or 0
    for x = math.floor(bb.left_top.x - m), math.ceil(bb.right_bottom.x + m) - 1 do
      for y = math.floor(bb.left_top.y - m), math.ceil(bb.right_bottom.y + m) - 1 do
        sc.blocked[K(x, y)] = why
      end
    end
  end
  for _, c in pairs(surface.find_entities_filtered{area = area, type = "cliff"}) do block_box(c.bounding_box, "cliff", 1) end   -- a cliff's collision reaches past its box
  -- everything already built (any force) is an obstacle; trees and rocks are removable. Asking the
  -- game for everything but nature keeps a wide scan fast (a forest is tens of thousands of trees)
  sc.removable = sc.removable + surface.count_entities_filtered{area = area, type = {"tree", "simple-entity"}}
  for _, e in pairs(surface.find_entities_filtered{area = area, invert = true,
                    type = {"tree", "simple-entity", "fish", "corpse", "resource", "cliff", "character",
                            "item-entity"}}) do
    if e.force and e.force.name == "enemy" then
      sc.enemies = sc.enemies + 1
      block_box(e.bounding_box, "enemy")
    else
      block_box(e.bounding_box, "built")
    end
  end
end

---------------------------------------------------------------------------- plan object
local Plan = {}
Plan.__index = Plan
M._Plan = Plan  -- exposed for offline profiling

local function new_plan(sc)
  return setmetatable({sc = sc, ents = {}, occ = {}, forbidden = {}, notes = {}, pole = "medium-electric-pole",
                       ug_axis = {}, tunnel = false, fnet = {}, pug_axis = {}}, Plan)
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
  self.ents[idx] = {name = name, x = cx, y = cy, w = w, h = h, dir = dir, recipe = recipe, stage = self.stage}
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
  local fn, pa = {}, {}
  for k, v in pairs(self.fnet) do fn[k] = v end
  for k, v in pairs(self.pug_axis) do pa[k] = v end
  return {ents, occ, forb, notes, ug, fn, pa}
end

function Plan:restore(s)
  self.ents, self.occ, self.forbidden, self.notes, self.ug_axis = s[1], s[2], s[3], s[4], s[5]
  self.fnet, self.pug_axis = s[6] or {}, s[7] or {}
end

local function fail(msg) error({fda = true, msg = msg}) end
local STEP4 = {[0] = {0, -1}, [4] = {1, 0}, [8] = {0, 1}, [12] = {-1, 0}}

-- keep the port tile and n tiles behind it (the way a belt comes in) free until connect() / coal_supply()
function Plan:reserve(port, n)
  local st = STEP4[port[3]] or {0, 0}
  if not port[3] then n = 0 end                  -- fluid port: just the tile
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
local MINED = {["iron-ore"] = true, ["copper-ore"] = true, coal = true, stone = true}
local function new_sat(plan, x0, y0, x1, y1, ore)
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
      if ore then
        if MINED[plan.sc.res[K(x0 + i - 1, y)] or ""] then acc = acc + 1 end
      elseif not plan:free_tile(x0 + i - 1, y) then acc = acc + 1 end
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
  -- candidate sites are only those next to an ore tile (scoring a wide scan's whole bounding box of
  -- the ore took over a minute on one test map), within 250 tiles of where the column is wanted
  local wx, wy = math.floor(c[1] / 50) * 50, math.floor(c[2] / 50) * 50
  local ck = ore .. ":" .. a .. (one and ":1" or "") .. ":" .. wx .. ":" .. wy
  local sites = self.sc.score_cache[ck]
  if not sites then
    sites = {}
    local cand = {}
    for k, amt in pairs(tiles) do
      local x, y = math.floor(k / 2000003) - 1000000, (k % 2000003) - 1000000
      -- (wx, wy) is the 50-tile cell of `near`: measure from its middle (v0.6g: a coal field 260
      -- tiles east was left out because the window started from the cell's corner)
      if math.abs(x - wx - 25) < 300 and math.abs(y - wy - 25) < 300 then
        for dx = -5, 4 do
          for dy = -5, 2 do cand[K(x + dx, y + dy)] = true end
        end
      end
    end
    local keys = {}
    for k in pairs(cand) do keys[#keys + 1] = k end
    table.sort(keys)
    for _, k in ipairs(keys) do
      local bx, y0 = math.floor(k / 2000003) - 1000000, (k % 2000003) - 1000000
      do
        do
          local score = mining_score(tiles, bx, y0, a, one, self.sc.res, ore)
          if score then sites[#sites + 1] = {bx, y0, score} end
        end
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
  if #cands == 0 and FDA_DEBUG == "site" then
    print("NOSITE", ore, kind, a, "near", c[1], c[2], "sites", #sites)
    local lo = {}
    for _, st in ipairs(sites) do
      local x0, x1, y1 = column_rect(kind or "electric", st[1], st[2], a, f)
      for x = x0, x1 do for y = st[2], y1 do
        local k = K(x, y)
        local why = self.sc.blocked[k] or (self.occ[k] and self.ents[self.occ[k]].name)
        if why then lo[why] = (lo[why] or 0) + 1 end
      end end
    end
    for k, v in pairs(lo) do print("  blocker", k, v) end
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
local POCKET = 600
-- opt (pipes): {pass = function(x, y) -> bool, ug_max = 10, axis = table of underground spans}
function Plan:route(start, goal, limit, tunnel, margin, opt)
  opt = opt or {}
  local pass = opt.pass or function(x, y) return self:free_tile(x, y) end
  local UG = opt.ug_max or UG_MAX
  local AX = opt.axis or self.ug_axis
  if not pass(start[1], start[2]) or not pass(goal[1], goal[2]) then return nil end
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
    while #todo > 0 and n <= POCKET do
      local t = table.remove(todo)
      for _, d in ipairs(dirs4) do
        -- an underground needs a straight free tile before its entrance and after its exit
        local jump = tunnel and pass(t[1] - d[1], t[2] - d[2])
        local axis = d[1] ~= 0 and "h" or "v"
        if jump and AX[K(t[1], t[2])] == axis then jump = false end
        for L = 1, jump and UG or 1 do
          local x, y = t[1] + d[1] * L, t[2] + d[2] * L
          local k = K(x, y)
          if L > 1 and AX[k] == axis then break end   -- an underground of the same axis is in the way
          if not seen[k] and inbox(x, y) and pass(x, y)
             and (L == 1 or pass(x + d[1], y + d[2]) or K(x + d[1], y + d[2]) == bkey) then
            seen[k] = true
            n = n + 1
            todo[#todo + 1] = {x, y}
          end
        end
      end
    end
    if FDA_DEBUG == "pocket" and goal[1] == -41 and goal[2] == -13 and a == goal then
      print("POCKET", n, #todo, seen[bkey])
      if n > POCKET then
        local r = {}
        for y = goal[2] - 8, goal[2] + 8 do
          local row = {}
          for x = goal[1] - 14, goal[1] + 14 do row[#row + 1] = seen[K(x, y)] and "o" or (pass(x, y) and "." or "#") end
          print(table.concat(row))
        end
        FDA_DEBUG = "x"
      end
    end
    if #todo == 0 and n <= POCKET and not seen[bkey] then return nil end
  end
  -- long routes (oil fields, far ores) use weighted A*: a few percent longer at most, many times faster
  local dist0 = math.abs(goal[1] - start[1]) + math.abs(goal[2] - start[2])
  local HW = dist0 > 200 and (opt.hw or 2) or dist0 > 60 and (opt.hw or 1.5) or 1
  local NOH = self.nohoriz
  local came, g, pos, via = {[sk] = false}, {[sk] = 0}, {[sk] = start}, {}
  local open = {}
  heap_push(open, 0, sk, start[1], start[2])
  local seen = 1
  -- a tile reached by coming out of an underground is a different search state (it may only go
  -- straight on), so it gets its own key (negative) and does not block normal arrivals
  local function push(cur, nx, ny, cost, tun, dkey)
    local nk = K(nx, ny)
    if tun then nk = -nk end
    if dkey then nk = 5e15 + nk * 4 + dkey end
    if came[nk] ~= nil then return end
    g[nk] = g[cur] + cost
    came[nk] = cur
    pos[nk] = {nx, ny}
    if tun then via[nk] = true end
    seen = seen + 1
    heap_push(open, g[nk] + HW * (math.abs(goal[1] - nx) + math.abs(goal[2] - ny)), nk, nx, ny)
  end
  while #open > 0 and seen < limit do
    local cur = heap_pop(open)[2]
    if cur == gk then break end
    local p = pos[cur]
    local prev = came[cur] and pos[came[cur]]
    local din = prev and {(p[1] - prev[1]) / math.max(1, math.abs(p[1] - prev[1]) + math.abs(p[2] - prev[2])),
                          (p[2] - prev[2]) / math.max(1, math.abs(p[1] - prev[1]) + math.abs(p[2] - prev[2]))}
    for di, d in ipairs(dirs4) do
      local straight = din and din[1] == d[1] and din[2] == d[2]
      -- inside the main bus a belt or pipe may only cross the lanes, never run along between them
      local along = NOH and d[2] == 0 and (NOH[K(p[1] + d[1], p[2])] or NOH[K(p[1], p[2])])
      if (not via[cur] or straight) and not along then       -- after an underground exit: straight on
        local nx, ny = p[1] + d[1], p[2] + d[2]
        local nk0 = K(nx, ny)
        if inbox(nx, ny) and pass(nx, ny) then
          if came[nk0] == nil then
            push(cur, nx, ny, 1 + ((din and not straight) and 0.2 or 0))
          elseif not opt.nodstate and tunnel and nk0 ~= gk and nk0 ~= sk and not pass(nx + d[1], ny + d[2]) then
            -- the tile was reached from another side; arriving this way it may still start an
            -- underground in this direction (v0.6f: a crude pipe could not get past a water pipe)
            push(cur, nx, ny, 1 + ((din and not straight) and 0.2 or 0), false, di)
          end
        end
      end
      -- underground: cur becomes the entrance (entered straight, not the start, not an exit itself)
      if tunnel and straight and not via[cur] and cur ~= sk and not (NOH and d[2] == 0 and NOH[K(p[1], p[2])]) then
        local axis = d[1] ~= 0 and "h" or "v"
        if not AX[K(p[1], p[2])] or AX[K(p[1], p[2])] ~= axis then
          for L = 2, UG do
            local nx, ny = p[1] + d[1] * L, p[2] + d[2] * L
            local nk = K(nx, ny)
            if AX[nk] == axis then break end
            local clash = false
            for j = 1, L - 1 do
              if AX[K(p[1] + d[1] * j, p[2] + d[2] * j)] == axis then clash = true break end
            end
            if clash then break end
            if nk ~= gk and inbox(nx, ny) and came[-nk] == nil and pass(nx, ny) then
              -- scaled with the heuristic weight: otherwise weighted A* chains undergrounds across
              -- open land (v0.6f: a 400-tile crude pipe of pipe-to-ground pairs had no room for pumps)
              push(cur, nx, ny, L * HW + 3, true)
            end
          end
        end
      end
    end
  end
  if RSTAT then
    RSTAT.n = RSTAT.n + 1; RSTAT.seen = RSTAT.seen + seen
    if came[gk] == nil then RSTAT.fail = RSTAT.fail + 1; RSTAT.fseen = RSTAT.fseen + seen end
    if seen > 20000 then print("BIG", seen, came[gk] ~= nil, start[1], start[2], goal[1], goal[2], debug.traceback("", 2):match("\n[^\n]*\n[^\n]*\n([^\n]*)")) end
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
    if seen_t[k] then
      -- a path through the same tile twice: search again without the extra states, then above ground
      if tunnel and not opt.nodstate then
        local o2 = {}
        for kk, v in pairs(opt) do o2[kk] = v end
        o2.nodstate = true
        return self:route(start, goal, limit, tunnel, margin, o2)
      end
      return tunnel and self:route(start, goal, limit, false, margin, opt) or nil
    end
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
local LOAD_KW = {["underground-belt"] = 0, splitter = 0, pumpjack = 90, ["oil-refinery"] = 420, ["chemical-plant"] = 210, pump = 30, ["electric-mining-drill"] = 90, ["electric-furnace"] = 180, ["assembling-machine-2"] = 150,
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
  local spots = {}
  if x0 then
    for c = 0, cells - 1 do spots[#spots + 1] = {x0 + 18 * (c % cols), y0 + 18 * math.floor(c / cols)} end
  else
    -- no room for one rectangle: place the 18x18 cells one by one, each as close to the first as
    -- the ground allows (neighbouring substations connect; the wiring bridges the rest)
    local R = 160
    local sat = new_sat(self, nx0 - R - 1, ny0 - R - 1, nx0 + R + 20, ny0 + R + 20)
    local taken = {}
    local function fits(x, y)
      if x < nx0 - R or y < ny0 - R or x > nx0 + R or y > ny0 + R then return false end
      if sat(x - 1, y - 1, 20, 20) ~= 0 then return false end
      for _, t in ipairs(taken) do
        if x > t[1] - 18 and x < t[1] + 18 and y > t[2] - 18 and y < t[2] + 18 then return false end
      end
      return true
    end
    for _ = 1, cells do
      local a = spots[1] or {nx0, ny0}
      local best
      if spots[1] then   -- grid spots next to the cells already placed first
        local bd
        for _, t in ipairs(spots) do
          for _, d in ipairs({{18, 0}, {-18, 0}, {0, 18}, {0, -18}}) do
            local x, y = t[1] + d[1], t[2] + d[2]
            local dd = (x - a[1]) ^ 2 + (y - a[2]) ^ 2
            if fits(x, y) and (not bd or dd < bd) then best, bd = {x, y}, dd end
          end
        end
      end
      if not best then
        for _, c in ipairs(cands) do   -- sorted by distance from `near`
          local x, y = math.floor(c[2]), math.floor(c[3])
          if fits(x, y) then best = {x, y}; break end
        end
      end
      if not best then
        for r = 93, R, 3 do
          for dx = -r, r, 3 do
            for _, dy in ipairs({-r, r}) do
              if not best and fits(nx0 + dx, ny0 + dy) then best = {nx0 + dx, ny0 + dy} end
              if not best and fits(nx0 + dy, ny0 + dx) then best = {nx0 + dy, ny0 + dx} end
            end
          end
          if best then break end
        end
      end
      if not best then fail("no room for a " .. Wd .. "x" .. Hd .. " solar field") end
      spots[#spots + 1] = best
      taken[#taken + 1] = best
    end
    x0, y0 = spots[1][1], spots[1][2]
  end
  local lp, la = panels, accus
  for c = 0, cells - 1 do
    local ox, oy = spots[c + 1][1], spots[c + 1][2]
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

---------------------------------------------------------------------------- construction robots
-- Roboports over the whole plan so construction robots can build it from a hub: one per 40x40
-- cell that holds part of the plan (construction radius 55 covers each cell with room to spare),
-- plus cells in between so all logistic areas (radius 25) touch. The hub roboport (first one, near
-- `hub`) gets storage chests for the building materials; with solar researched, a few panels and an
-- accumulator keep it running until the factory's power plant is up.
local CELL = 40

function Plan:find_spot(cx, cy, w, h, R, extra)
  for r = 0, R do
    for dx = -r, r do
      for _, dy in ipairs(r == 0 and {0} or {-r, r}) do
        for _, sw in ipairs(dx == dy and {false} or {false, true}) do
          local x, y = cx + (sw and dy or dx), cy + (sw and dx or dy)
          if self:free_rect(x, y, w, h) and (not extra or extra(x, y)) then return x, y end
        end
      end
      if r > 0 then
        for dy = -r + 1, r - 1 do
          for _, x in ipairs({cx - r, cx + r}) do
            local y = cy + dy
            if self:free_rect(x, y, w, h) and (not extra or extra(x, y)) then return x, y end
          end
        end
      end
    end
  end
end

-- Stages: 0 hub (built at once from the player's items), 1 the power plant's core (boilers,
-- engines, offshore pump and their pipes, or solar panels) within reach of the hub's roboports,
-- 2 the rest of the power plant (its coal supply) with the roboports and poles on the way to it,
-- 3 everything else. Each stage is placed as ghosts once the one before is built.
local COAL_LINE = {["transport-belt"] = true, ["underground-belt"] = true, splitter = true,
                   ["electric-mining-drill"] = true, ["burner-mining-drill"] = true}

function Plan:robot_network(near, kit)
  local pole = kit.pole
  local core = {}
  for _, e in ipairs(self.ents) do
    if e.stage == 1 and not COAL_LINE[e.name] and not REACH[e.name] then core[#core + 1] = e end
  end
  -- 1. the hub next to the power plant's core
  local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
  for _, e in ipairs(core) do
    x0, y0, x1, y1 = math.min(x0, e.x), math.min(y0, e.y), math.max(x1, e.x), math.max(y1, e.y)
  end
  local hcx, hcy = math.floor(near[1]), math.floor(near[2])
  if #core > 0 then hcx, hcy = math.floor((x0 + x1) / 2), math.floor((y0 + y1) / 2) end
  local x, y = self:find_spot(hcx - 2, hcy - 2, 4, 4, 45, function(x, y)
    if not self:free_tile(x - 1, y) or not self:free_rect(x, y + 5, 4, 2) then return false end
    if kit.bootsolar and not self:free_rect(x + 5, y, 16, 14) then return false end
    return true
  end)
  if not x then fail("no room for the robot hub (roboport, storage chests, solar panels) near the power plant") end
  local function hubadd(...) local i = self:add(...); self.ents[i].hub = true; self.ents[i].stage = 0; return i end
  hubadd("roboport", x + 2, y + 2)
  hubadd(pole, x - 0.5, y + 0.5)
  for k = 0, 7 do hubadd(self.storage_chest or "storage-chest", x + (k % 4) + 0.5, y + 5.5 + math.floor(k / 4)) end
  if kit.bootsolar then
    -- 16 panels in four rows, two rows of poles between them, 8 accumulators beside (~1 MW by day)
    local X, Y = x + 5, y
    for _, py in ipairs({0, 4, 7, 11}) do
      for k = 0, 3 do hubadd("solar-panel", X + 3 * k + 1.5, Y + py + 1.5) end
    end
    for _, py in ipairs({3, 10}) do
      for k = 0, 2 do hubadd(pole, X + 1.5 + 5 * k, Y + py + 0.5) end
    end
    for k = 0, 7 do hubadd("accumulator", X + 12 + 2 * (k % 2) + 1, Y + 2 * math.floor(k / 2) + 1) end
  end
  local hx, hy = x + 2, y + 2
  local ports = {{hx, hy}}
  local function covered(e)
    for _, q in ipairs(ports) do
      if math.abs(e.x - q[1]) <= 52 and math.abs(e.y - q[2]) <= 52 then return true end
    end
    return false
  end
  local function linked(ax, ay)
    for _, q in ipairs(ports) do
      if math.abs(q[1] - ax) <= 49 and math.abs(q[2] - ay) <= 49 then return true end
    end
    return false
  end
  local function put(cx, cy, R)
    return self:find_spot(cx, cy, 4, 4, R, function(x, y) return self:free_tile(x - 1, y) end)
  end
  -- up to two more roboports with the hub where the core reaches beyond it (they share its panels)
  for _ = 1, 2 do
    local far
    for _, e in ipairs(core) do if not covered(e) then far = e break end end
    if not far then break end
    -- half-way from the hub towards it, still linked to the hub's network
    local tx = math.floor(hx + math.max(-45, math.min(45, far.x - hx)))
    local ty = math.floor(hy + math.max(-45, math.min(45, far.y - hy)))
    local px, py = put(tx - 2, ty - 2, 8)
    if not px or not linked(px + 2, py + 2) then break end
    hubadd("roboport", px + 2, py + 2)
    hubadd(pole, px - 0.5, py + 0.5)
    ports[#ports + 1] = {px + 2, py + 2}
  end
  -- what of the power plant the hub cannot reach comes in stage 2
  for _, e in ipairs(self.ents) do
    if e.stage == 1 and not covered(e) then e.stage = 2 end
  end
  -- 2. roboports over the whole plan, one per 40x40 cell that holds part of it, plus cells in
  -- between so all logistic areas (radius 25) touch. Those on the way to stage-2 parts: stage 2.
  local cells, list = {}, {}
  local function cell(i, j)
    local k = K(i, j)
    if not cells[k] then cells[k] = {i, j}; list[#list + 1] = cells[k] end
    return cells[k]
  end
  local function cell_of(e) return cell(math.floor((e.x - hx) / CELL + 0.5), math.floor((e.y - hy) / CELL + 0.5)) end
  cell(0, 0)
  for _, e in ipairs(self.ents) do cell_of(e) end
  local reached, order = {[K(0, 0)] = true}, {cells[K(0, 0)]}
  local function spread()
    local i = 1
    while i <= #order do
      local c = order[i]
      for di = -1, 1 do
        for dj = -1, 1 do
          local k = K(c[1] + di, c[2] + dj)
          if cells[k] and not reached[k] then reached[k] = true; cells[k].parent = c; order[#order + 1] = cells[k] end
        end
      end
      i = i + 1
    end
  end
  spread()
  while #order < #list do
    local best
    for _, c in ipairs(list) do
      if not reached[K(c[1], c[2])] then
        for _, r in ipairs(order) do
          local d = math.max(math.abs(c[1] - r[1]), math.abs(c[2] - r[2]))
          if not best or d < best[1] then best = {d, c, r} end
        end
      end
    end
    local c, r = best[2], best[3]
    local i, j = r[1], r[2]
    while math.max(math.abs(c[1] - i), math.abs(c[2] - j)) > 1 do
      if i ~= c[1] then i = i + (c[1] > i and 1 or -1) end
      if j ~= c[2] then j = j + (c[2] > j and 1 or -1) end
      cell(i, j)
    end
    spread()
  end
  for _, e in ipairs(self.ents) do
    if e.stage == 2 then
      local c = cell_of(e)
      while c and not c.early do c.early = true; c = c.parent end
    end
  end
  local n = #ports
  local function port(px, py, st)
    local ri = self:add("roboport", px + 2, py + 2)
    local pi = self:add(pole, px - 0.5, py + 0.5)
    self.ents[ri].stage, self.ents[pi].stage = st, st
    ports[#ports + 1] = {px + 2, py + 2}
    n = n + 1
  end
  for idx = 2, #order do
    local c = order[idx]
    local st = c.early and 2 or 3
    local cx, cy = hx + c[1] * CELL - 2, hy + c[2] * CELL - 2
    local px, py = put(cx, cy, 4)
    if not px then px, py = put(cx, cy, 12) end
    if not px then px, py = put(cx, cy, 22) end
    if px and not linked(px + 2, py + 2) then
      local best
      for _, q in ipairs(ports) do
        local d = math.max(math.abs(q[1] - px - 2), math.abs(q[2] - py - 2))
        if not best or d < best[1] then best = {d, q} end
      end
      local mx, my = put(math.floor((best[2][1] + px + 2) / 2) - 2, math.floor((best[2][2] + py + 2) / 2) - 2, 6)
      if mx then port(mx, my, st) end
    end
    if px then port(px, py, st) end
  end
  self.notes[#self.notes + 1] = string.format("construction robots: %d roboports, hub at (%d,%d) by the power plant", n, x, y)
end

-- after the wiring: poles that join stage-2 roboports and parts to the power plant come in stage 2
-- (shortest wire paths); the hub's poles join the plant in stage 1. All other poles: stage 3.
function Plan:stage_poles(wires)
  local adj = {}
  for _, w in ipairs(wires) do
    adj[w[1]] = adj[w[1]] or {}; adj[w[2]] = adj[w[2]] or {}
    table.insert(adj[w[1]], w[2]); table.insert(adj[w[2]], w[1])
  end
  local function is_pole(i) return REACH[self.ents[i].name] ~= nil end
  local parent, q, h = {}, {}, 1
  for i, e in ipairs(self.ents) do
    if is_pole(i) and e.stage == 1 then parent[i] = 0; q[#q + 1] = i end
  end
  while h <= #q do
    local a = q[h]; h = h + 1
    for _, b in ipairs(adj[a] or {}) do
      if parent[b] == nil and is_pole(b) then parent[b] = a; q[#q + 1] = b end
    end
  end
  local function join(i, st)
    local j = i
    while j and j ~= 0 do
      local e = self.ents[j]
      if (e.stage or 3) > st then e.stage = st end
      j = parent[j]
    end
  end
  for i, e in ipairs(self.ents) do
    if is_pole(i) and parent[i] ~= nil then
      if e.stage == 0 then join(i, 1) elseif e.stage == 2 then join(i, 2) end
    end
    -- stage-2 entities next to a pole: that pole too (drills, roboports)
  end
  for i, e in ipairs(self.ents) do
    if e.stage == nil then e.stage = 3 end
  end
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
    if i < B - 1 then
      self:add("pipe", X + 3.5, oy + 11.5)
      self.fnet[K(X + 3, oy + 11)] = "water"
    end
    self.forbidden[K(X + 1, oy - 1)] = true
    self.fnet[K(X + 1, oy - 1)] = "x"                     -- steam engine's free steam connection
  end
  for x = 0, 4 * B - 2 do self:add("transport-belt", ox + x + 0.5, oy + 13.5, E) end
  -- water enters at whichever end of the boiler row faces the pump; coal always from the west
  local water_port = water_east and {ox + 4 * B - 1, oy + 11} or {ox - 1, oy + 11}
  local coal_port = {ox - 1, oy + 13, E}
  self.forbidden[K(ox + 4 * B - 1, oy + 13)] = true
  if water_east then self.forbidden[K(ox - 1, oy + 11)] = true else self.forbidden[K(ox + 4 * B - 1, oy + 11)] = true end
  -- the boiler row's unused water end must not touch another fluid either
  if water_east then self.fnet[K(ox - 1, oy + 11)] = "water" else self.fnet[K(ox + 4 * B - 1, oy + 11)] = "water" end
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
  local tried_at = {}
  for _, c in ipairs(cands) do
    if tried >= 12 then break end
    -- spread the tries along the shore: the land next to one shore spot is often all taken
    local near_tried = false
    for _, t in ipairs(tried_at) do
      if math.abs(t[1] - c[2]) + math.abs(t[2] - c[3]) < 16 then near_tried = true break end
    end
    if not near_tried then tried_at[#tried_at + 1] = {c[2], c[3]} end
    for _, dir in ipairs(near_tried and {} or {N, E, S, W}) do
      local px, py = c[2] + 0.5, c[3] + 0.5
      if self:free_tile(c[2], c[3]) and sc.can_place("offshore-pump", px, py, dir) then
        local out = pump_output(px, py, dir)
        if self:free_tile(out[1], out[2]) then
          tried = tried + 1
          local snap = self:snapshot()
          local ok, err = pcall(function()
            self:add("offshore-pump", px, py, dir)
            self.forbidden[K(out[1], out[2])] = nil
            -- the boilers may stand up to 60 tiles from the pump (a water pipe joins them): the land
            -- by the shore is often taken by the factory (v0.7e: 5 of 9 sites failed here)
            local R = 60
            local blocked = new_sat(self, out[1] - R - 2 - W4, out[2] - R - 2 - H, out[1] + R + 2 + W4, out[2] + R + 2 + H)
            local sites = {}
            for dx = -R, R, 3 do
              for dy = -R, R, 3 do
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
                self.fnet[K(wport[1], wport[2])] = "water"
                local okp, np = pcall(function() return self:pipe_connect(out, wport, "water", "the boilers") end)
                for i, t in ipairs(keep) do self.forbidden[K(t[1], t[2])] = was[i] end
                if not okp then error(np) end
                self.steam = {coal_port = cport, boilers = B, at = {sites[si][2], sites[si][3]}, pipe = np}
                self:coal_supply(cport, math.max(1, math.ceil(B * 0.45 - 1e-9)), kit, "boilers")
              end)
              if ok2 then return end
              if FDA_DEBUG then print("steam site", sites[si][2], sites[si][3], type(err2) == "table" and err2.msg or err2) end
              self:restore(snap2)
              if type(err2) ~= "table" or not err2.fda then error(err2) end
              -- no coal anywhere does not get better at another shore spot
              if err2.msg:find("no free coal site", 1, true) then error(err2) end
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
          if err.msg:find("no free coal site", 1, true) then error(err) end
        end
      end
    end
  end
  if FDA_DEBUG then
    local a, b, c2 = 0, 0, 0
    for _, c in ipairs(cands) do
      if not self:free_tile(c[2], c[3]) then a = a + 1 else
        local any = false
        for _, dir in ipairs({N, E, S, W}) do
          if sc.can_place("offshore-pump", c[2] + 0.5, c[3] + 0.5, dir) then
            any = true
            local out = pump_output(c[2] + 0.5, c[3] + 0.5, dir)
            if not self:free_tile(out[1], out[2]) then c2 = c2 + 1 end
          end
        end
        if not any then b = b + 1 end
      end
    end
    print("STEAMFAIL cands", #cands, "occupied", a, "noplace", b, "outblocked", c2)
  end
  fail("no usable shore for steam power within 200 tiles")
end

-- a coal mining column whose belt is routed to port {x, y, dir}
function Plan:coal_supply(port, pairs, kit, what, ore)
  ore = ore or "coal"
  for _, k in ipairs(port.reserved or {}) do self.forbidden[k] = nil end
  local last = "?"
  local nopath = 0
  for rank = 0, 3 do
    if nopath >= 2 then break end   -- two mining sites could not reach the port: a third will not
    local snap = self:snapshot()
    local ok, err = pcall(function()
      local bx, y0 = self:find_site(ore, "mine", pairs, 0, rank, {port[1], port[2]})
      local out = self:place_mine_column(ore, bx, y0, pairs, kit)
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
                   or (rank == 0 and self:route(out, {port[1], port[2]}, 600000, self.tunnel, 130))
      if FDA_DEBUG and not path then
        if not DUMPED then DUMPED = true; self:dump(port[1], port[2], 14, 8, {{port[1], port[2], "@"}}) end
        print("  coal route debug: notunnel", self:route(out, {port[1], port[2]}, nil, false) and "ok" or "nil",
              "biglimit", self:route(out, {port[1], port[2]}, 2000000, self.tunnel, 120) and "ok" or "nil", "tunnel", tostring(self.tunnel))
      end
      if not path then fail("no " .. ore .. " belt path to the " .. what) end
      self:lay_belt(path, port[3])
      self.notes[#self.notes + 1] = string.format("%s belt to the %s: %d tiles", ore, what, #path)
    end)
    if ok then return end
    self:restore(snap)
    if type(err) ~= "table" or not err.fda then error(err) end
    if err.msg:find("belt path", 1, true) then nopath = nopath + 1 end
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
    -- follow a path around obstacles for short gaps; long lines (far pumpjacks) go straight, which
    -- is cheap, and each pole steps aside if its spot is taken
    local path = sa and sb and best[1] < 60 and self:route(sa, sb, 20000, false, 10)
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
      local mined = {coal = true, stone = true, ["crude-oil"] = true, water = true}
      if ed.item and not mined[ed.item] and not seen[ed.item] then
        seen[ed.item] = true; list[#list + 1] = ed.item
      end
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
          p.stage = 1                                  -- built first by robots
          if kit.power == "solar" then
            p:solar_field({p.block_at[1] + 5, p.block_at[2] + 5})
          elseif kit.power == "steam" then
            p:steam_power({p.block_at[1] + 5, p.block_at[2] + 5}, kit)
          end
          if kit.robots then p:robot_network({p.block_at[1] + 5, p.block_at[2] + 5}, kit) end
          p.stage = nil
          p.wire_list = p:wires()
          if kit.robots then p:stage_poles(p.wire_list) end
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
    ports[p.name] = {cx + p.x, cy + p.y, p.dir, fluid = p.fluid and p.item or nil}
    port_tiles[K(cx + p.x, cy + p.y)] = true
  end
  for key, f in pairs(block.fluids or {}) do
    local x, y = key:match("^(-?%d+),(-?%d+)$")
    self.fnet[K(cx + tonumber(x), cy + tonumber(y))] = f
  end
  for _, t in ipairs(block.fluid_targets or {}) do self.fnet[K(cx + t[1], cy + t[2])] = "x" end
  -- keep a short approach open in front of every input port until its own belt is routed
  for _, p in ipairs(block.inputs) do
    local st = STEP[p.dir] or {0, 0}
    local res = {}
    for d = 0, p.dir and 3 or 0 do
      local x, y = cx + p.x - st[1] * d, cy + p.y - st[2] * d
      local k = K(x, y)
      if not self.occ[k] and (d == 0 or not self.forbidden[k]) and not self.sc.blocked[k] then
        self.forbidden[k] = true
        res[#res + 1] = k
      end
    end
    ports[p.name].reserved = res
    -- a fluid port's approach is claimed for its fluid, so other pipes keep one tile away from it
    if p.fluid then
      -- and so are the tiles beside it: another fluid's pipe alongside would make the approach
      -- unusable (v0.8: lubricant ran past the processing units' acid port)
      for d = 0, 3 do
        local ax, ay = cx + p.x - st[1] * d, cy + p.y - st[2] * d
        self.fnet[K(ax, ay)] = p.item
        for _, sd in ipairs({{st[2], st[1]}, {-st[2], -st[1]}}) do
          local k = K(ax + sd[1], ay + sd[2])
          if self.fnet[k] == nil then self.fnet[k] = p.item end
        end
      end
    end
  end
  local out = block.output and {cx + block.output.x, cy + block.output.y}
  if out then port_tiles[K(out[1], out[2])] = true end
  local outs
  if block.outputs then
    outs = {}
    for item, o in pairs(block.outputs) do
      outs[item] = {cx + o.x, cy + o.y}
      port_tiles[K(cx + o.x, cy + o.y)] = true
    end
  end
  -- fluid outputs (lubricant, sulfuric acid): the first tile of the pipe that leaves the block
  local fouts
  if block.fluid_outputs then
    fouts = {}
    for fluid, o in pairs(block.fluid_outputs) do
      local t = {cx + o.x, cy + o.y, reserved = {}}
      fouts[fluid] = t
      port_tiles[K(t[1], t[2])] = true
      self.fnet[K(t[1], t[2])] = fluid
      -- keep the way out open until the pipe is laid (a belt laid along the block walled it in)
      if o.dir then
        local st = STEP[o.dir]
        for d = 1, 3 do
          local k = K(t[1] + st[1] * d, t[2] + st[2] * d)
          if not self.occ[k] then self.forbidden[k] = true; t.reserved[#t.reserved + 1] = k end
          self.fnet[k] = self.fnet[k] or fluid
        end
      end
    end
  end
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
  return ports, out, outs, fouts
end

-- a second consumer of a fluid joins the pipe network already laid for it (sulfuric acid feeds the
-- processing units and the batteries): from the consumer's port to a free tile next to that network
function Plan:pipe_join(fluid, goal, what)
  if goal.reserved then for _, k in ipairs(goal.reserved) do self.forbidden[k] = nil end end
  local cands = {}
  for idx, e in ipairs(self.ents) do
    if e.name == "pipe" or e.name == "pipe-to-ground" then
      local x, y = math.floor(e.x), math.floor(e.y)
      if e.net == fluid then
        for _, d in ipairs({{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) do
          local nx, ny = x + d[1], y + d[2]
          if self:fluid_ok(nx, ny, fluid) then
            cands[#cands + 1] = {math.abs(nx - goal[1]) + math.abs(ny - goal[2]), nx, ny}
          end
        end
      end
    end
  end
  table.sort(cands, function(a, b)
    if a[1] ~= b[1] then return a[1] < b[1] end
    if a[2] ~= b[2] then return a[2] < b[2] end
    return a[3] < b[3]
  end)
  local tried = 0
  for _, c in ipairs(cands) do
    if tried >= 4 then break end
    tried = tried + 1
    local snap = self:snapshot()
    local ok, err = pcall(self.pipe_connect, self, {c[2], c[3]}, {goal[1], goal[2], reserved = goal.reserved}, fluid, what)
    if ok then return end
    self:restore(snap)
    if type(err) ~= "table" or not err.fda then error(err) end
  end
  fail("no pipe to join " .. fluid .. " for " .. what)
end

-- sites (top-left) for a w x h rectangle plus margin, nearest to `near` first
-- avoid_ore: sites on ore patches go last (a factory block on the coal field takes the coal away from
-- the furnaces; v0.6 test map 689207087 then belted coal in from 300 tiles away)
function Plan:rect_sites(near, w, h, radius, margin, step, avoid_ore)
  margin, step = margin or 2, step or 2
  local fx, fy = math.floor(near[1]), math.floor(near[2])
  local bx0, by0, bx1, by1 = fx - radius - margin - w, fy - radius - margin - h, fx + radius + margin + w, fy + radius + margin + h
  local blocked = new_sat(self, bx0, by0, bx1, by1)
  local ore = avoid_ore and new_sat(self, bx0, by0, bx1, by1, true)
  local c = {}
  for dx = -radius, radius, step do
    for dy = -radius, radius, step do
      local cx, cy = fx + dx, fy + dy
      if blocked(cx - margin, cy - margin, w + 2 * margin, h + 2 * margin) == 0 then
        local on_ore = ore and ore(cx, cy, w, h) > 0 and 1 or 0
        c[#c + 1] = {dx * dx + dy * dy, cx, cy, on_ore}
      end
    end
  end
  table.sort(c, function(a, b)
    if (a[4] or 0) ~= (b[4] or 0) then return (a[4] or 0) < (b[4] or 0) end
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
      do
        local a, b = {port[1] + 8, port[2] + 3}, {port[1] + 8, port[2] - 1}
        local r = self:route(a, b, nil, self.tunnel)
        local r2 = self:route(from, {port[1], port[2]}, 2000000, self.tunnel, 80)
        local r3 = self:route(from, {port[1], port[2]}, 2000000, self.tunnel, 80, {nodstate = true})
        local r4 = self:route({port[1] + 8, port[2] + 5}, {port[1], port[2]}, nil, self.tunnel)
        for _, st in ipairs({{port[1] + 8, port[2] - 1}, {port[1], port[2] - 1}, {port[1] - 1, port[2] - 1}, {port[1] - 2, port[2]}, {port[1] + 2, port[2] - 2}}) do
          local rr = self:route(st, {port[1], port[2]}, nil, self.tunnel)
          print("NEAR", st[1] - port[1], st[2] - port[2], self:free_tile(st[1], st[2]), rr and #rr or "nil")
        end
        for _, st in ipairs({{port[1] + 8, port[2] + 3}, {port[1] + 8, port[2] + 4}, {port[1] + 8, port[2] + 5}}) do
          for _, tg in ipairs({{port[1] + 8, port[2] - 1}, {port[1], port[2]}}) do
            local rr = self:route(st, tg, nil, self.tunnel)
            local rn = self:route(st, tg, nil, self.tunnel, nil, {nodstate = true})
            print("PAIR", st[2] - port[2], tg[1] - port[1], tg[2] - port[2], rr and #rr or "nil", rn and #rn or "nil")
          end
        end
        print("BIGTRY", r2 and #r2 or "nil", "nodstate", r3 and #r3 or "nil", "from+8,+5", r4 and #r4 or "nil")
        print("CROSS", a[1], a[2], "->", b[1], b[2], r and #r or "nil", "tunnel", tostring(self.tunnel),
              "pass a", self:free_tile(a[1], a[2]), "b", self:free_tile(b[1], b[2]))
      end
      for _, dd in ipairs({{0, -6}, {0, -3}, {0, -2}, {-6, 0}, {0, 6}}) do
        local st2 = {port[1] + dd[1], port[2] + dd[2]}
        local r = self:route(st2, {port[1], port[2]}, nil, self.tunnel)
        print("TRY from", st2[1], st2[2], r and #r or "nil", "nodstate", (self:route(st2, {port[1], port[2]}, nil, self.tunnel, nil, {nodstate = true}) or {}) and "x")
      end
      do
        local seen, todo, n = {[K(from[1], from[2])] = true}, {{from[1], from[2]}}, 0
        local tgt = K(port[1], port[2] - 6)
        local minx, maxx, miny, maxy = 1e9, -1e9, 1e9, -1e9
        while #todo > 0 and n < 60000 do
          local t = table.remove(todo, 1); n = n + 1
          minx, maxx, miny, maxy = math.min(minx, t[1]), math.max(maxx, t[1]), math.min(miny, t[2]), math.max(maxy, t[2])
          for _, d in ipairs({{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) do
            local x, y = t[1] + d[1], t[2] + d[2]
            if not seen[K(x, y)] and self:free_tile(x, y) and math.abs(x - port[1]) < 60 and math.abs(y - port[2]) < 60 then
              seen[K(x, y)] = true; todo[#todo + 1] = {x, y}
            end
          end
        end
        print("FLOOD from start (no tunnels)", n, "reaches north-of-goal", seen[tgt] and "yes" or "no", minx, maxx, miny, maxy)
      end
      print("-- around the source")
      self:dump(from[1], from[2], 20, 8, {{from[1], from[2], "S"}})
    end
    fail("no belt path for " .. what)
  end
  self:lay_belt(path, port[3])
  if FDA_DEBUG == "conn" then
    print("CONN", what, from[1], from[2], "->", port[1], port[2], port[3], "len", #path,
          "last", path[#path][1], path[#path][2])
  end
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
      for d = 1, 8 do                         -- the plate belt arrives from the north: keep it open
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
  if port.alt then
    local snap = self:snapshot()
    local ok, err = pcall(self.raw_source1, self, edge, port, kit, coal_ports)
    if ok then return end
    self:restore(snap)
    if type(err) ~= "table" or not err.fda then error(err) end
    return self:raw_source1(edge, port.alt, kit, coal_ports)
  end
  return self:raw_source1(edge, port, kit, coal_ports)
end

function Plan:raw_source1(edge, port, kit, coal_ports)
  local item, rate = edge.item, edge.rate * 1.2
  if item == "coal" or item == "stone" then
    -- raw ore straight from a mining column (a pair of drills mines ~1 ore/s)
    self:coal_supply(port, math.max(1, math.ceil(rate - 1e-9)), kit, edge.to .. " (" .. item .. ")", item)
    return
  end
  local last = "?"
  local nopath = 0
  for rank = 0, 3 do
    -- the port could not be reached from two sites: it will not be from a third (v0.7d: 179 s spent)
    if nopath >= 2 then break end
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
    if last:find("no belt path", 1, true) then nopath = nopath + 1 end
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
      -- only the tiles behind a splitter's inputs must stay empty (a belt there would feed it);
      -- forbidding the whole hub rectangle walled some outputs in (v0.7: an output with no way out)
      for i = 0, k - 2 do
        local kk = K(ox + 2 * i, oy + i + 1)
        if not self.occ[kk] and not keep[kk] then self.forbidden[kk] = true end
      end
      -- reserved until routed, with the tile ahead (a belt routed earlier along an output walled it in)
      for _, o in ipairs(outs) do
        self.forbidden[K(o[1], o[2])] = true
        if not self.occ[K(o[1] + 1, o[2])] then self.forbidden[K(o[1] + 1, o[2])] = true end
      end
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
  local hopeless = false
  for rank = 0, 2 do
    if hopeless then break end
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
      local bad = {}   -- "i:gi" pairs that failed as the first route of a permutation
      for _, perm in ipairs(perms) do
        local skip = false
        for i, gi in ipairs(perm) do if bad[i .. ":" .. gi] then skip = true end end
        local snap2 = self:snapshot()
        local okp, ep = true, nil
        if skip then okp, ep = false, {fda = true, msg = why} else
        okp, ep = pcall(function()
          for i, gi in ipairs(perm) do
            local o, g = hub.outs[i], group[gi]
            self.forbidden[K(o[1], o[2])] = nil; self.forbidden[K(o[1] + 1, o[2])] = nil
            local okc, ec = pcall(self.connect, self, o, g[2], item .. " to " .. g[1].to)
            if not okc then
              -- the first route of a permutation sees the same map every time: remember the failure
              bad[i .. ":" .. gi] = true
              error(ec)
            end
          end
        end)
        end
        if okp then routed = true break end
        self:restore(snap2)
        if type(ep) ~= "table" or not ep.fda then error(ep) end
        why = ep.msg
      end
      if not routed then
        -- a consumer no hub output could reach will not be reached from another column either
        for gi = 1, #group do
          local all = true
          for i = 1, #group do if not bad[i .. ":" .. gi] then all = false end end
          if all then hopeless = true end
        end
        fail(why)
      end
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

---------------------------------------------------------------------------- fluids (v0.6)
-- self.fnet[K] = fluid name of every pipe tile and fluid-box target tile ("x" = keep every pipe away).
-- A pipe of fluid f may stand on a tile only if that tile and its 4 neighbours hold no other fluid,
-- so separate networks never touch. Underground pipes (pipe-to-ground, up to 10 tiles) cross belts.
local PJ_POS = {[0] = {1, -1}, [4] = {1, 1}, [8] = {-1, 1}, [12] = {-1, -1}}   -- pumpjack output (data.raw)

function Plan:fluid_ok(x, y, fluid)
  if not self:free_tile(x, y) then return false end
  local f = self.fnet[K(x, y)]
  if f and f ~= fluid then return false end
  for _, d in ipairs({{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) do
    local g = self.fnet[K(x + d[1], y + d[2])]
    if g and g ~= fluid then return false end
  end
  return true
end

-- Factorio 2.x stops fluid in a pipe network longer than ~320 tiles ("pipeline overextended", seen in
-- the v0.6a test). A pump splits the network, so long pipes get one every PUMP_EVERY tiles (the pump
-- takes two straight above-ground tiles and faces the flow, which runs from path[1] to path[#path]).
local PUMP_EVERY, PUMP_MAX = 150, 280
function Plan:lay_pipe(path, fluid)
  local function dir_to(a, b)
    local dx, dy = b[1] - a[1], b[2] - a[2]
    if dx > 0 then return E elseif dx < 0 then return W elseif dy > 0 then return S else return N end
  end
  -- path lists entities: an underground pair skips the tiles between, so measure in tiles
  local pump_at = {}
  if self.pumps then
    local cum, since = 0, 0
    local worst = 0
    for i = 2, #path do
      local step = math.abs(path[i][1] - path[i - 1][1]) + math.abs(path[i][2] - path[i - 1][2])
      cum = cum + step
      since = since + step
      -- a pump takes path[i], path[i+1] (plain pipe tiles in a straight line, in line with the
      -- pipe before and after it; those may be underground ends, which connect straight on)
      if since >= PUMP_EVERY and i <= #path - 2 and not path[i].ug and not path[i + 1].ug
         and not pump_at[i - 1]
         and dir_to(path[i - 1], path[i]) == dir_to(path[i], path[i + 1])
         and dir_to(path[i], path[i + 1]) == dir_to(path[i + 1], path[i + 2]) then
        pump_at[i] = dir_to(path[i], path[i + 1])
        since = 0
      end
      if since > worst then worst = since end
    end
    if worst > PUMP_MAX then
      if FDA_DEBUG then
        local m = {}
        for i = 1, #path do m[#m + 1] = path[i].ug and (path[i].ug == "input" and "[" or "]") or "-" end
        print("PUMPLESS", worst, #path, path[1][1], path[1][2], path[#path][1], path[#path][2], table.concat(m))
      end
      self.notes[#self.notes + 1] = string.format("warning: %d tiles of pipe without a pump", worst)
      fail("no room for the pumps a long pipe needs")
    end
  end
  local skip = false
  for i, t in ipairs(path) do
    if skip then
      skip = false
      self.fnet[K(t[1], t[2])] = fluid
    elseif pump_at[i] then
      local o = path[i + 1]
      local idx = self:add("pump", (t[1] + o[1]) / 2 + 0.5, (t[2] + o[2]) / 2 + 0.5, pump_at[i])
      self.fnet[K(t[1], t[2])] = fluid
      self:pole_near(self.ents[idx], 1)
      skip = true
    elseif t.ug == "input" then
      local d = dir_to(t, path[i + 1])
      self:add("pipe-to-ground", t[1] + 0.5, t[2] + 0.5, (d + 8) % 16)
      local o = path[i + 1]
      local axis = (o[1] ~= t[1]) and "h" or "v"
      local sx = o[1] > t[1] and 1 or (o[1] < t[1] and -1 or 0)
      local sy = o[2] > t[2] and 1 or (o[2] < t[2] and -1 or 0)
      local x, y = t[1], t[2]
      while true do
        self.pug_axis[K(x, y)] = axis
        if x == o[1] and y == o[2] then break end
        x, y = x + sx, y + sy
      end
    elseif t.ug == "output" then
      self:add("pipe-to-ground", t[1] + 0.5, t[2] + 0.5, dir_to(path[i - 1], t))
    else
      local pidx = self:add("pipe", t[1] + 0.5, t[2] + 0.5)
      self.ents[pidx].net = fluid          -- a routed pipe: other consumers of the fluid may join it
    end
    self.fnet[K(t[1], t[2])] = fluid
  end
  -- a long pipe (oil from a far field) gets a power line beside it: the pumps on it and the
  -- pumpjacks at its end need electricity (v0.6f: pumpjacks 400 tiles out had none, no crude came)
  if #path > 40 then
    local reach = ({["small-electric-pole"] = 7.5, ["medium-electric-pole"] = 9, substation = 18})[self.pole] or 7.5
    local gap = reach - 1.5
    local last
    for i = #path, 1, -1 do
      local t = path[i]
      if not last or (t[1] - last[1]) ^ 2 + (t[2] - last[2]) ^ 2 > gap * gap then
        for _, d in ipairs({{1, 0}, {-1, 0}, {0, 1}, {0, -1}, {1, 1}, {-1, -1}, {1, -1}, {-1, 1}}) do
          local x, y = t[1] + d[1], t[2] + d[2]
          local k = K(x, y)
          if (not last or (x - last[1]) ^ 2 + (y - last[2]) ^ 2 <= reach * reach)
             and self:pole_ok(x + 0.5, y + 0.5) and not self.forbidden[k] and not self.fnet[k] then
            self:add(self.pole, x + 0.5, y + 0.5)
            last = {x, y}
            break
          end
        end
      end
    end
  end
end

function Plan:pipe_connect(from, goal, fluid, what)
  if from.reserved then for _, k in ipairs(from.reserved) do self.forbidden[k] = nil end end
  if goal.reserved then for _, k in ipairs(goal.reserved) do self.forbidden[k] = nil end end
  local opt = {pass = function(x, y) return self:fluid_ok(x, y, fluid) end, ug_max = 10, axis = self.pug_axis}
  local far = math.abs(goal[1] - from[1]) + math.abs(goal[2] - from[2]) > 150
  local path = (not far and self:route(from, {goal[1], goal[2]}, nil, true, nil, opt))
             or self:route(from, {goal[1], goal[2]}, far and 400000 or nil, true, 70, opt)
  if not path and FDA_DEBUG == "pipe" and far then
    local big = self:route(from, {goal[1], goal[2]}, 3000000, true, 120, opt)
    print("PIPEDIAG", from[1], from[2], goal[1], goal[2], "biglimit", big and #big or "nil")
    if not big then
      -- flood from the goal: how big is its region?
      local seen, n, todo = {[K(goal[1], goal[2])] = true}, 1, {{goal[1], goal[2]}}
      local minx, maxx, miny, maxy = goal[1], goal[1], goal[2], goal[2]
      while #todo > 0 and n < 300000 do
        local t = table.remove(todo, 1)
        for _, d in ipairs({{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) do
          local x, y = t[1] + d[1], t[2] + d[2]
          if not seen[K(x, y)] and self:fluid_ok(x, y, fluid) then
            seen[K(x, y)] = true; n = n + 1; todo[#todo + 1] = {x, y}
            minx, maxx, miny, maxy = math.min(minx, x), math.max(maxx, x), math.min(miny, y), math.max(maxy, y)
          end
        end
      end
      print("PIPEDIAG flood", n, minx, maxx, miny, maxy)
      for y = goal[2] - 2, goal[2] + 3 do
        local r = {}
        for x = goal[1] - 12, goal[1] + 8 do
          local f = self.fnet[K(x, y)]
          r[#r + 1] = (x == goal[1] and y == goal[2]) and "@" or self:fluid_ok(x, y, fluid) and "o" or (f and f:sub(1, 1)) or (self.forbidden[K(x, y)] and "x") or (self.occ[K(x, y)] and "#") or "-"
        end
        print(table.concat(r))
      end
      local x, y = goal[1] + 2, goal[2] + 1
      print("T", x, y, self:free_tile(x, y), tostring(self.sc.blocked[K(x, y)]), tostring(self.fnet[K(x, y)]))
      for _, d in ipairs({{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) do print(" nb", d[1], d[2], tostring(self.fnet[K(x + d[1], y + d[2])])) end
      for _, st in ipairs({{goal[1] + 2, goal[2]}, {goal[1] + 3, goal[2]}, {goal[1] + 2, goal[2] - 3}, {goal[1] + 7, goal[2]}, {goal[1] + 8, goal[2]}, {goal[1] + 9, goal[2]}}) do
        local r = self:route(st, {goal[1], goal[2]}, 200000, true, 30, opt)
        print("SHORT", st[1], st[2], self:fluid_ok(st[1], st[2], fluid), r and #r or "nil")
      end
      for y = goal[2] - 4, goal[2] + 4 do
        local r = {}
        for x = goal[1] - 2, goal[1] + 10 do
          local a = self.pug_axis[K(x, y)]
          r[#r + 1] = a or (self:fluid_ok(x, y, fluid) and "o" or "-")
        end
        print("AX", table.concat(r))
      end
      print("reserved", goal.reserved and #goal.reserved, "forb", self.forbidden[K(goal[1] + 1, goal[2])], self.forbidden[K(goal[1], goal[2])])
    end
  end
  if not path and FDA_DEBUG == "pipe2" then
    print("PIPEFAIL", what, from[1], from[2], "->", goal[1], goal[2], "fromok", self:fluid_ok(from[1], from[2], fluid))
    for _, c in ipairs({from, goal}) do
      for y = c[2] - 4, c[2] + 4 do
        local r = {}
        for x = c[1] - 8, c[1] + 8 do
          local k = K(x, y)
          local f = self.fnet[k]
          r[#r + 1] = (x == c[1] and y == c[2]) and "@" or (self:fluid_ok(x, y, fluid) and "o")
                      or (self.occ[k] and "#") or (self.forbidden[k] and "x") or (f and f:sub(1, 1)) or "-"
        end
        print(table.concat(r))
      end
      print("--")
    end
  end
  if not path then fail("no pipe path for " .. what) end
  self:lay_pipe(path, fluid)
  return #path
end

-- a pole next to an entity (pumpjacks stand away from everything else)
function Plan:pole_near(e, r)
  for d = 1, 3 do
    for ox = -r - d, r + d do
      for _, oy in ipairs({-r - d, r + d}) do
        for _, xy in ipairs({{e.x + ox, e.y + oy}, {e.x + oy, e.y + ox}}) do
          local px, py = math.floor(xy[1]) + 0.5, math.floor(xy[2]) + 0.5
          if self:pole_ok(px, py) and not self.forbidden[K(math.floor(px), math.floor(py))]
             and not self.fnet[K(math.floor(px), math.floor(py))] then
            self:add(self.pole, px, py)
            return
          end
        end
      end
    end
  end
end

-- pumpjacks on the oil wells nearest to `port` until they give `need` crude oil/s (10/s at 100 % yield)
function Plan:oil_field(port, need)
  local wells = {}
  for _, w in ipairs(self.sc.wells) do
    wells[#wells + 1] = {(w.x - port[1]) ^ 2 + (w.y - port[2]) ^ 2, w}
  end
  if #wells == 0 then fail("no crude oil within the scanned area") end
  table.sort(wells, function(a, b) return a[1] < b[1] end)
  local total, placed, tried_first = 0, 0, 0
  local nblocked, npipe, lasterr = 0, 0, "-"
  for i = 1, math.min(#wells, 40) do
    if total >= need * 1.2 or placed >= 10 then break end
    local w = wells[i][2]
    if not self:free_rect(math.floor(w.x) - 1, math.floor(w.y) - 1, 3, 3) then nblocked = nblocked + 1 end
    if self:free_rect(math.floor(w.x) - 1, math.floor(w.y) - 1, 3, 3) then
      for _, d in ipairs({N, E, S, W}) do
        local pp = PJ_POS[d]
        local st = STEP[d]
        local out = {math.floor(w.x + pp[1]) + st[1], math.floor(w.y + pp[2]) + st[2]}
        local snap = self:snapshot()
        local ok, err = pcall(function()
          local idx = self:add("pumpjack", w.x, w.y, d)
          self.fnet[K(out[1], out[2])] = nil
          local goal = port
          if placed > 0 then
            -- join the crude network at the nearest free tile next to it
            local best
            for k, f in pairs(self.fnet) do
              if f == "crude-oil" then
                local x, y = math.floor(k / 2000003) - 1000000, (k % 2000003) - 1000000
                for _, dd in ipairs({{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) do
                  local nx, ny = x + dd[1], y + dd[2]
                  if self:fluid_ok(nx, ny, "crude-oil") then
                    local dist = math.abs(nx - out[1]) + math.abs(ny - out[2])
                    if not best or dist < best[1] then best = {dist, nx, ny} end
                  end
                end
              end
            end
            if not best then fail("crude network closed") end
            goal = {best[2], best[3]}
          end
          self:pipe_connect(out, goal, "crude-oil", "crude oil")
          self:pole_near(self.ents[idx], 1.5)
        end)
        if ok then
          placed = placed + 1
          total = total + well_rate(w.amount)
          break
        end
        self:restore(snap)
        if type(err) ~= "table" or not err.fda then error(err) end
        npipe, lasterr = npipe + 1, err.msg
        -- the first (long) pipe hardly depends on the pumpjack's direction: next well instead
        if placed == 0 and math.sqrt(wells[i][1]) > 100 then break end
      end
      if placed == 0 then
        -- the first pipe is the long one; if two wells cannot reach the refineries, none will
        tried_first = tried_first + 1
        if tried_first >= 2 then break end
      end
    end
  end
  if placed == 0 then
    fail(string.format("no pumpjack could be connected to the refineries (%d wells, %d blocked, %d pipe failures: %s; port %d,%d)",
                       #wells, nblocked, npipe, lasterr, port[1], port[2]))
  end
  self.notes[#self.notes + 1] = string.format("oil: %d pumpjacks, about %.0f crude oil/s (need %.0f)", placed, total, need)
end

---------------------------------------------------------------------------- oil by train
-- A far oil field (pipeline over RAIL_FROM tiles) is served by a train instead: pumpjacks pipe into
-- a loading station by the wells, a single track runs to an unloading station by the factory, and a
-- train (locomotive, fluid wagon, locomotive: no turning loop, no signals) shuttles between them.
-- The stations are dead ends; pumps stand on both sides of the wagon (measured, railprobe 3-4: three
-- of eight spots on a side reach the wagon's tanks, so all eight get one), joined by a pipe that
-- passes under the track. The unloading side keeps a storage tank. The locomotive arriving at the
-- unloading station is refuelled from a chest by an inserter.
local RAIL_FROM = 180

function Plan:add_raw(name, x, y, dir)
  local idx = #self.ents + 1
  self.ents[idx] = {name = name, x = x, y = y, w = 2, h = 2, dir = dir or 0, stage = self.stage}
  return idx
end

function Plan:add_rail(r)
  local idx = self:add_raw(r.name, r.x, r.y, r.dir)
  local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
  local tiles = r.piece and RAILS.footprint(r.piece, r.tx, r.ty, 1) or nil
  if not tiles then
    tiles = {}
    for ox = -1, 0 do for oy = -1, 0 do tiles[#tiles + 1] = {math.floor(r.x) + ox, math.floor(r.y) + oy} end end
  end
  for _, t in ipairs(tiles) do
    self.occ[K(t[1], t[2])] = idx
    x0, y0, x1, y1 = math.min(x0, t[1]), math.min(y0, t[2]), math.max(x1, t[1] + 1), math.max(y1, t[2] + 1)
  end
  self.ents[idx].clear = {x0, y0, x1, y1}
  return idx
end

-- tiles outside a storage tank where pipes connect (from the prototype; 2.x default otherwise)
local function tank_conns(x, y, dir)
  local ok, res = pcall(function()
    local r = {}
    for _, pc in ipairs(prototypes.entity["storage-tank"].fluidbox_prototypes[1].pipe_connections) do
      local p = pc.positions[dir / 4 + 1]
      local d = (pc.direction + dir) % 16
      r[#r + 1] = {math.floor(x + p.x) + STEP4[d][1], math.floor(y + p.y) + STEP4[d][2]}
    end
    return r
  end)
  if ok and res and #res > 0 then return res end
  return {{math.floor(x) - 1, math.floor(y) - 2}, {math.floor(x) + 2, math.floor(y) + 1},
          {math.floor(x) + 1, math.floor(y) + 2}, {math.floor(x) - 2, math.floor(y) - 1}}
end

-- the station rectangle (track, pumps, pipes, stop, refuelling) as tiles in station coordinates:
-- `a` along the track from the open end, `l` across it (right side positive)
local function st_tile(st, a, l)
  local u, rt = st.u, st.right
  return st.ox + u[1] * a + rt[1] * l, st.oy + u[2] * a + rt[2] * l
end

-- try to lay out a station whose open end is (ox, oy), track heading d; nil when it does not fit
function Plan:rail_station(ox, oy, d, load, name)
  local st = RAILS.station(ox, oy, d)
  st.ox, st.oy = ox, oy
  -- quick look first: the open end, the middle and the dead end of the track
  for _, a in ipairs({0.5, 15.5, 29.5}) do
    local x, y = st_tile(st, a, 0.5)
    if not self:free_tile(math.floor(x), math.floor(y)) then return nil end
  end
  -- area: along 0..30, across -6..6 (tile corners); everything must be free
  -- (with three more free tiles on each side: room for the pipes and poles that join it)
  for a = 0, 29 do
    for l = -9, 8 do
      local x, y = st_tile(st, a + 0.5, l + 0.5)
      if not self:free_tile(math.floor(x), math.floor(y)) then return nil end
    end
  end
  -- the route needs a free tile in front of the open end
  local fx, fy = st_tile(st, -1.5, 0.5)
  if not self:free_tile(math.floor(fx), math.floor(fy)) then return nil end
  for _, r in ipairs(st.rails) do self:add_rail(r) end
  local u, rt = st.u, st.right
  local sk = self:add("train-stop", st.stop.x, st.stop.y, st.stop.dir)
  self.ents[sk].stop_name = name
  -- the wagon's centre: 10 tiles behind the stop's rail point
  local WC = st.cars[2]
  local function at(along, lat) return WC.x + u[1] * along + rt[1] * lat, WC.y + u[2] * along + rt[2] * lat end
  local function dir_of(vx, vy) return (vx == 1 and E) or (vx == -1 and W) or (vy == 1 and S) or N end
  local pumps = {}
  for _, side in ipairs({1, -1}) do
    local vx, vy = rt[1] * side, rt[2] * side
    local pd = load and dir_of(-vx, -vy) or dir_of(vx, vy)        -- loading: into the wagon
    for k = -4, 3 do
      local cx, cy = at(k + 0.5, side * 2)
      pumps[#pumps + 1] = self:add("pump", cx, cy, pd)
      local px, py = at(k + 0.5, side * 3.5)
      local pi = self:add("pipe", px, py)
      self.ents[pi].net = "crude-oil"
      self.fnet[K(math.floor(px), math.floor(py))] = "crude-oil"
    end
    -- the two sides meet under the track, beside the next car
    for _, l in ipairs({3.5, 2.5}) do
      local px, py = at(4.5, side * l)
      local pi = self:add("pipe", px, py)
      self.fnet[K(math.floor(px), math.floor(py))] = "crude-oil"
    end
    local gx, gy = at(4.5, side * 1.5)
    local gi = self:add("pipe-to-ground", gx, gy, dir_of(vx, vy))
    self.fnet[K(math.floor(gx), math.floor(gy))] = "crude-oil"
    -- power for the pumps
    for _, a in ipairs({-2.5, 2.5}) do
      local qx, qy = at(a, side * 4.5)
      self:add(self.pole, qx, qy)
    end
  end
  -- where the rest of the oil system joins: out of the station area, from the end of the left row
  for _, l in ipairs({-4.5, -5.5}) do
    local px, py = at(-3.5, l)
    self:add("pipe", px, py)
    self.fnet[K(math.floor(px), math.floor(py))] = "crude-oil"
  end
  local jx, jy = at(-3.5, -6.5)
  local join = {math.floor(jx), math.floor(jy)}
  local refuel
  if not load then
    -- refuelling both locomotives (each leads one way): chest + inserter on the left of each
    local lf = {-rt[1], -rt[2]}
    for _, F in ipairs({st.cars[1], st.cars[3]}) do
      local ix, iy = F.x + lf[1] * 1.5 + u[1] * 0.5, F.y + lf[2] * 1.5 + u[2] * 0.5
      self:add("inserter", ix, iy, dir_of(lf[1], lf[2]))
      local ci = self:add("iron-chest", F.x + lf[1] * 2.5 + u[1] * 0.5, F.y + lf[2] * 2.5 + u[2] * 0.5)
      self.ents[ci].fuel_chest = true
      self:add(self.pole, F.x + lf[1] * 2.5 + u[1] * 2.5, F.y + lf[2] * 2.5 + u[2] * 2.5)
      refuel = ci
    end
  end
  -- the rest of the station area stays clear
  for a = 0, 29 do
    for l = -6, 5 do
      local x, y = st_tile(st, a + 0.5, l + 0.5)
      local k = K(math.floor(x), math.floor(y))
      if not self.occ[k] then self.forbidden[k] = true end
    end
  end
  self.forbidden[K(join[1], join[2])] = nil
  st.join, st.load, st.name, st.refuel = join, load, name, refuel
  return st
end

-- candidate stations near (x, y): open ends on the rail grid, all four directions, nearest first
function Plan:find_station(x, y, R, load, name, toward, accept, max_tries)
  local c = {}
  for dx = -R, R, 2 do
    for dy = -R, R, 2 do
      for _, d in ipairs({N, E, S, W}) do
        local ox, oy = math.floor(x) + dx, math.floor(y) + dy
        -- open ends of N-S track: x odd, y even; of E-W track: x even, y odd
        if d == N or d == S then
          if ox % 2 == 0 then ox = ox + 1 end
          if oy % 2 == 1 then oy = oy + 1 end
        else
          if ox % 2 == 1 then ox = ox + 1 end
          if oy % 2 == 0 then oy = oy + 1 end
        end
        -- prefer stations whose open end faces the other end of the line
        local u = RAILS.U[d]
        local face = toward and (-(u[1] * (toward[1] - ox) + u[2] * (toward[2] - oy))) or 0
        c[#c + 1] = {dx * dx + dy * dy - face * 2, ox, oy, d}
      end
    end
  end
  table.sort(c, function(a, b) return a[1] < b[1] end)
  local tries, fits, why = 0, 0, nil
  local failed = {}
  for _, q in ipairs(c) do
    -- after a rejected station, try somewhere else (not the same pocket again)
    local near_fail = false
    for _, f in ipairs(failed) do
      if math.abs(f[1] - q[2]) < 24 and math.abs(f[2] - q[3]) < 24 then near_fail = true break end
    end
    if near_fail then goto continue end
    local snap = self:snapshot()
    local st = self:rail_station(q[2], q[3], q[4], load, name)
    if st then
      fits = fits + 1
      if not accept then return st end
      local ok, err = pcall(accept, st)
      if ok then return st end
      if type(err) ~= "table" or not err.fda then error(err) end
      why = err.msg
      failed[#failed + 1] = {q[2], q[3]}
      if fits >= (max_tries or 12) then self:restore(snap) break end
    end
    self:restore(snap)
    tries = tries + 1
    if tries > 4000 then break end
    ::continue::
  end
  return nil, why
end

function Plan:oil_rail(port, need, kit)
  local wells = {}
  for _, w in ipairs(self.sc.wells) do wells[#wells + 1] = {(w.x - port[1]) ^ 2 + (w.y - port[2]) ^ 2, w} end
  table.sort(wells, function(a, b) return a[1] < b[1] end)
  local w0 = wells[1][2]
  local tag = string.format("%d,%d", math.floor(w0.x), math.floor(w0.y))
  -- loading station by the wells, the wells piped into it
  local A = self:find_station(w0.x, w0.y, 30, true, "FDA oil load " .. tag, {port[1], port[2]})
  if not A then fail("no room for a loading station by the oil field") end
  -- unloading station by the factory, out where the track can leave it (belts wall the inside in):
  -- each candidate gets its storage tank, the pipe to the oil block and the track to the oil field
  local path
  local function accept(B)
    local tank
    for r = 0, 12 do
      for dx = -r, r do
        for _, dy in ipairs(r == 0 and {0} or {-r, r}) do
          if not tank then
            local tx, ty = B.join[1] + dx, B.join[2] + dy
            if self:free_rect(tx - 1, ty - 1, 3, 3) then
              local snap = self:snapshot()
              local ok = pcall(function()
                tank = self:add("storage-tank", tx + 0.5, ty + 0.5, N)
                local cs = tank_conns(tx + 0.5, ty + 0.5, N)
                self:pipe_connect(B.join, cs[1], "crude-oil", "crude oil to the tank")
                self:pipe_connect(cs[3] or cs[2], port, "crude-oil", "crude oil to the refinery")
              end)
              if not ok then self:restore(snap); tank = nil end
            end
          end
        end
      end
      if tank then break end
    end
    if not tank then fail("no room for the oil storage tank at the unloading station") end
    -- the track, searched from the factory end (an enclosed station fails fast)
    local function near_open(x, y)
      for _, o in ipairs({A.open, B.open}) do
        if math.abs(x + 0.5 - o[1]) <= 2.5 and math.abs(y + 0.5 - o[2]) <= 2.5 then return true end
      end
      return false
    end
    local res = self.sc.res
    local free = function(x, y)
      local rk = res[K(x, y)]
      if rk and rk ~= "crude-oil" then return false end      -- keep ore patches for mining
      if self:free_tile(x, y) then return true end
      local i = self.occ[K(x, y)]
      return i and self.ents[i].name:find("rail") ~= nil and near_open(x, y)
    end
    local err
    path, err = RAILS.route(B.open, {A.open[1], A.open[2], (A.open[3] + 8) % 16}, free, {limit = 250000})
    if not path and FDA_DEBUG == "rail" then print("RAIL TRY B", B.ox, B.oy, B.stop.dir, err) end
    if not path then fail("no rail route from the unloading station: " .. tostring(err)) end
    B.tank = tank
  end
  local B, why = self:find_station(port[1], port[2], 130, false, "FDA oil unload " .. tag, {w0.x, w0.y}, accept, 14)
  if not B then fail("no unloading station near the oil block with a track to the oil field (" .. tostring(why) .. ")") end
  for _, r in ipairs(path) do self:add_rail(r) end
  -- the wells (their pipes pass under the track where they must)
  self:oil_field({A.join[1], A.join[2]}, need * 2)
  -- the train waits at the loading station: front locomotive towards its dead end
  local d = A.stop.dir
  local cars = {{"locomotive", d}, {"fluid-wagon", d}, {"locomotive", (d + 8) % 16}}
  local sched = {{station = A.name, wait = {{type = "time", ticks = 60 * 45, compare_type = "or"},
                                            {type = "full", compare_type = "or"}}},
                 {station = B.name, wait = {{type = "empty", compare_type = "or"},
                                            {type = "time", ticks = 60 * 60, compare_type = "or"}}}}
  for i, c in ipairs(cars) do
    local idx = self:add_raw(c[1], A.cars[i].x, A.cars[i].y, c[2])
    self.ents[idx].train = {sched = sched, cars = 3}
  end
  self.notes[#self.notes + 1] = string.format("oil by train: %d rail pieces, loading station at (%d,%d), unloading at (%d,%d)",
                                              #path + #A.rails + #B.rails, A.ox, A.oy, B.ox, B.oy)
end

-- offshore pumps on the shore nearest to `near` (the game checks each placement)
function Plan:pump_sites(near, max_d)
  local sc = self.sc
  if not sc.can_place then fail("cannot check offshore pump placement") end
  local cands, seen = {}, {}
  for _, w in ipairs(sc.water) do
    local dd = (w[1] - near[1]) ^ 2 + (w[2] - near[2]) ^ 2
    if dd < max_d * max_d then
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
  table.sort(cands, function(p, q)
    if p[1] ~= q[1] then return p[1] < q[1] end
    if p[2] ~= q[2] then return p[2] < q[2] end
    return p[3] < q[3]
  end)
  return cands
end

function Plan:water_source(port)
  local tried, fails = 0, 0
  for _, c in ipairs(self:pump_sites(port, 350)) do
    if tried >= 12 then break end
    for _, dir in ipairs({N, E, S, W}) do
      local px, py = c[2] + 0.5, c[3] + 0.5
      if self:free_tile(c[2], c[3]) and self.sc.can_place("offshore-pump", px, py, dir) then
        local out = M.pump_output(px, py, dir)
        if self:fluid_ok(out[1], out[2], "water") then
          tried = tried + 1
          local snap = self:snapshot()
          local ok, err = pcall(function()
            self:add("offshore-pump", px, py, dir)
            self:pipe_connect(out, port, "water", "water")
          end)
          if ok then
            self.notes[#self.notes + 1] = string.format("water: offshore pump at (%d,%d)", c[2], c[3])
            return
          end
          self:restore(snap)
          fails = fails + 1
          if FDA_DEBUG == "water" and fails == 1 then
            print("WATER FAIL", out[1], out[2], "->", port[1], port[2], "startok", self:fluid_ok(out[1], out[2], "water"))
            self:add("offshore-pump", px, py, dir)
            if port.reserved then for _, k in ipairs(port.reserved) do self.forbidden[k] = nil end end
            local seen, todo = {[K(out[1], out[2])] = true}, {out}
            while #todo > 0 do
              local t = table.remove(todo)
              for _, d in ipairs({{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) do
                local x, y = t[1] + d[1], t[2] + d[2]
                if not seen[K(x, y)] and math.abs(x - port[1]) < 40 and math.abs(y - port[2]) < 40 and self:fluid_ok(x, y, "water") then
                  seen[K(x, y)] = true; todo[#todo + 1] = {x, y}
                end
              end
            end
            for y = port[2] - 14, out[2] + 2 do
              local r = {}
              for x = port[1] - 25, port[1] + 15 do
                local k = K(x, y)
                local c = seen[k] and "o" or (self.occ[k] and (self.ents[self.occ[k]].name == "pipe" and "p" or "#")) or (self.forbidden[k] and "x") or (self.fnet[k] and "f") or (self.sc.blocked[k] and "~") or "-"
                if x == port[1] and y == port[2] then c = "@" end
                r[#r + 1] = c
              end
              print(table.concat(r))
            end
            for _, xy in ipairs({{0, 0}, {1, 0}, {2, 0}, {1, -1}, {1, 1}, {0, -1}, {0, 1}}) do
              local k = K(port[1] + xy[1], port[2] + xy[2])
              print("N", xy[1], xy[2], tostring(self.fnet[k]), self.occ[k] and self.ents[self.occ[k]].name, self.forbidden[k])
            end
            self:restore(snap)
            self:dump(port[1], port[2], 25, 12, {{port[1], port[2], "@"}})
            for y = port[2] - 3, port[2] + 3 do
              local r = {}
              for x = port[1] - 6, port[1] + 6 do
                local f = self.fnet[K(x, y)]
                r[#r + 1] = self:fluid_ok(x, y, "water") and "o" or (f and f:sub(1, 1) or "-")
              end
              print(table.concat(r))
            end
          end
          if fails >= 4 then fail("no pipe path from the shore to the chemical plants") end
          if type(err) ~= "table" or not err.fda then error(err) end
        end
      end
    end
  end
  fail("no water for the chemical plants within 350 tiles")
end

-- step timings for the test harness (game profilers; nothing offline)
M.steps = {}
local function prof_start()
  if helpers and helpers.create_profiler then return helpers.create_profiler() end
end
local function prof_note(label, pr)
  if pr then pr.stop(); M.steps[#M.steps + 1] = {"", label, " ", pr} end
end

-- raw materials, coal, power and wires: shared by the graph and bus planners
local function finish_plan(p, raws, kit, coal_ports, tag, pr)
  -- fluids first (pipes are the hardest to fit), then belts
  local belts_raw = {}
  -- water first (a short pipe next to the block), then crude; if that fails the other order
  local function fluids(order)
    for _, item in ipairs(order) do
      for _, r in ipairs(raws) do
        if r[1].item == item then
          if item == "water" then p:water_source(r[2])
          else
            -- a far oil field gets a train when rails are researched; a pipeline otherwise
            local near
            for _, w in ipairs(p.sc.wells) do
              local d = math.sqrt((w.x - r[2][1]) ^ 2 + (w.y - r[2][2]) ^ 2)
              if not near or d < near then near = d end
            end
            local done = false
            if kit.rail and near and near > RAIL_FROM then
              local snap = p:snapshot()
              local ok, err = pcall(function() p:oil_rail(r[2], r[1].rate, kit) end)
              if ok then done = true
              else
                p:restore(snap)
                if type(err) ~= "table" or not err.fda then error(err) end
                p.notes[#p.notes + 1] = "oil train: " .. err.msg .. "; a pipeline instead"
              end
            end
            if not done then p:oil_field(r[2], r[1].rate) end
          end
        end
      end
    end
  end
  local fsnap = p:snapshot()
  local okF, eF = pcall(fluids, {"water", "crude-oil"})
  if not okF then
    if type(eF) ~= "table" or not eF.fda then error(eF) end
    p:restore(fsnap)
    fluids({"crude-oil", "water"})
  end
  for _, r in ipairs(raws) do
    if r[1].item ~= "water" and r[1].item ~= "crude-oil" then belts_raw[#belts_raw + 1] = r end
  end
  raws = belts_raw
  prof_note(tag .. " fluids", pr); pr = prof_start()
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
    -- one column feeds at most ~6 items/s (longer columns rarely fit on a patch): share the
    -- smaller demands, give the big ones their own columns
    table.sort(grp, function(a, b) return a[1].rate < b[1].rate end)
    local share, alone, sum = {}, {}, 0
    for _, r in ipairs(grp) do
      -- at most three consumers per column: a hub's outputs are tried in every order (3! = 6)
      if (sum + r[1].rate) * 1.2 <= 6 and #share < 3 then share[#share + 1] = r; sum = sum + r[1].rate
      else alone[#alone + 1] = r end
    end
    local shared = false
    local why
    if #share >= 2 and kit.split and it ~= "coal" and it ~= "stone" then shared, why = p:shared_source(share, kit, coal_ports) end
    if FDA_DEBUG and #share >= 2 and not shared then print("shared source failed", it, why) end
    if not shared then for _, r in ipairs(share) do alone[#alone + 1] = r end end
    for _, r in ipairs(alone) do p:raw_source(r[1], r[2], kit, coal_ports) end
  end
  prof_note(tag .. " raw", pr); pr = prof_start()
  local net = {}
  for _, cp in ipairs(coal_ports) do net[#net + 1] = {cp[1], cp[2] .. " furnaces", 0.08} end
  if #net > 0 then p:coal_network(net, kit) end
  prof_note(tag .. " coal", pr); pr = prof_start()
  p.stage = 1                                  -- built first by robots
  if kit.power == "solar" then
    p:solar_field({p.block_at[1] + 5, p.block_at[2] + 5})
  elseif kit.power == "steam" then
    p:steam_power({p.block_at[1] + 5, p.block_at[2] + 5}, kit)
  end
  prof_note(tag .. " power", pr); pr = prof_start()
  if kit.robots then p:robot_network({p.block_at[1] + 5, p.block_at[2] + 5}, kit) end
  p.stage = nil
  prof_note(tag .. " robots", pr); pr = prof_start()
  p.wire_list = p:wires()
  if kit.robots then p:stage_poles(p.wire_list) end
  p.kit = kit
  prof_note(tag .. " wires", pr)
end

function M.plan_graph(sc, graph, kit)
  if graph.bus or (FDA_BUS) then return M.plan_bus(sc, graph, kit) end
  M.steps = {}
  local last_err, errs = "unknown", {}
  local short_n, short_msg = 0, nil
  local final = graph.nodes.final
  local c0 = {sc.center.x, sc.center.y}
  local probe = new_plan(sc)
  local finals = probe:rect_sites(c0, final.w + 4, final.h + 4, 60, 2, 4, true)
  for fi = 1, math.min(#finals, 12) do
    local p = new_plan(sc)
    p.pole = kit.pole
    p.tunnel = kit.ug and true or false
    p.pumps = kit.pump
    local pr_site = prof_start()
    local pr = prof_start()
    local ok, err = pcall(function()
      local placed = {}          -- node id -> {ports, out}
      local fx, fy = finals[fi][2] + 2, finals[fi][3] + 2
      local ports = p:place_gblock(final, fx, fy)
      placed.final = {ports = ports}
      p.block_at = {fx, fy}
      p.notes[#p.notes + 1] = string.format("%s final block at (%d,%d)", graph.product, fx, fy)
      local coal_ports, raws = {}, {}
      -- a node feeding several blocks (steel, circuits, advanced circuits for production science)
      -- sends its belt through a splitter hub, one hub output per consumer
      local ncons = {}
      local function okey(e) return e.from .. "|" .. (e.out or "") end
      for _, e in ipairs(graph.edges) do
        if e.from ~= "raw" and not e.fluid then ncons[okey(e)] = (ncons[okey(e)] or 0) + 1 end
      end
      local function deliver(key, out, port, what)
        local k = ncons[key] or 1
        if k < 2 then p:connect(out, port, what) return nil end
        if not kit.split then fail(key .. " feeds " .. k .. " blocks: splitters are not researched") end
        local hub = p:place_hub(k, {(out[1] * 2 + port[1]) / 3, (out[2] * 2 + port[2]) / 3})
        p:connect(out, hub.entry, key .. " trunk")
        local o = table.remove(hub.outs, 1)
        p.forbidden[K(o[1], o[2])] = nil; p.forbidden[K(o[1] + 1, o[2])] = nil
        p:connect(o, port, what)
        return hub.outs
      end
      -- one edge from an already placed node: a fluid pipe (first consumer: from the block's outlet,
      -- later ones join that pipe), the next splitter-hub output, or a block output used first now
      local function feed(pl, edge, port)
        local what = (edge.out or edge.from) .. " to " .. edge.to
        if edge.fluid then
          pl.fjoined = pl.fjoined or {}
          if pl.fjoined[edge.out] then
            p:pipe_join(edge.out, port, what)
          else
            local src = pl.fouts and pl.fouts[edge.out]
            if not src then fail(edge.from .. ": no fluid output " .. tostring(edge.out)) end
            p:pipe_connect(src, port, edge.out, what)
            pl.fjoined[edge.out] = true
          end
          return
        end
        pl.hubs = pl.hubs or {}
        local key = okey(edge)
        local hub = pl.hubs[key]
        if hub then
          local bi, bd = nil, math.huge
          for i, o in ipairs(hub) do
            local d = math.abs(o[1] - port[1]) + math.abs(o[2] - port[2])
            if d < bd then bi, bd = i, d end
          end
          if not bi then fail(edge.from .. ": no hub output left") end
          local o = table.remove(hub, bi)
          p.forbidden[K(o[1], o[2])] = nil; p.forbidden[K(o[1] + 1, o[2])] = nil
          p:connect(o, port, what)
          return
        end
        local src = edge.out and pl.outs and pl.outs[edge.out] or pl.out
        if not src then fail(edge.from .. ": no output for " .. tostring(edge.out)) end
        pl.hubs[key] = deliver(key, src, port, what) or {}
      end
      for _, edge in ipairs(graph.edges) do
        local target = placed[edge.to]
        if not target then fail("graph order: " .. edge.to .. " not placed before its inputs") end
        local port = target.ports[edge.port]
        if not port then fail(edge.to .. " has no port " .. tostring(edge.port)) end
        if edge.from == "raw" then
          raws[#raws + 1] = {edge, port}
        else
          local node = graph.nodes[edge.from]
          local done, last = false, "?"
          if placed[edge.from] then
            feed(placed[edge.from], edge, port)
            done = true
          elseif node.smelter then
            local snap = p:snapshot()
            local okS, eS = pcall(function()
              local shared = (ncons[okey(edge)] or 1) > 1
              local sm = p:place_smelter(node, {port[1] - 8, port[2] - 8}, kit, not shared and port or nil,
                                         node.output .. " to " .. edge.to)
              if sm.coal then coal_ports[#coal_ports + 1] = {sm.coal, node.output} end
              placed[edge.from] = {ports = {["in"] = sm.port}, out = sm.out, hubs = {}}
              if shared then placed[edge.from].hubs[okey(edge)] = deliver(okey(edge), sm.out, port, node.output .. " to " .. edge.to) end
            end)
            if okS then done = true else
              p:restore(snap)
              if type(eS) ~= "table" or not eS.fda then error(eS) end
              last = eS.msg
            end
          else
            local sites = p:rect_sites({port[1] - node.w - 4, port[2] - 2}, node.w + 4, node.h + 4, 40, graph.spacing or 3, 2, true)
            for si = 1, math.min(#sites, 15) do
              local snap = p:snapshot()
              local okB, eB = pcall(function()
                local bx, by = sites[si][2] + 2, sites[si][3] + 2
                local ports_b, out, outs, fouts = p:place_gblock(node, bx, by)
                local pl = {ports = ports_b, out = out, outs = outs, fouts = fouts, hubs = {}}
                feed(pl, edge, port)
                placed[edge.from] = pl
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
      prof_note("site " .. fi .. " blocks", pr); pr = prof_start()
      finish_plan(p, raws, kit, coal_ports, "site " .. fi, pr)
    end)
    prof_note("site " .. fi .. " total" .. (ok and "" or (" FAIL " .. tostring(type(err) == "table" and err.msg or err))), pr_site)
    if ok then return p end
    if type(err) == "table" and err.fda then
      last_err = err.msg
      errs[#errs + 1] = string.format("site %d (%d,%d): %s", fi, finals[fi][2], finals[fi][3], err.msg)
      -- the same ore shortage at three factory sites in a row: the map has too little of that ore
      -- here, and nine more sites would only spend minutes finding that out (v0.7f: 161 s)
      if err.msg:find("^no free .* site") then
        short_n = (short_msg == err.msg) and short_n + 1 or 1
        short_msg = err.msg
        if short_n >= 3 then
          errs[#errs + 1] = "stopped: not enough ore near here (stand closer to bigger ore patches)"
          break
        end
      else short_n, short_msg = 0, nil end
      if FDA_DEBUG then print("SITEFAIL", errs[#errs]) end
    else error(err) end
  end
  return nil, last_err .. (#errs > 1 and (" | " .. table.concat(errs, " | ")) or "")
end


-- ---------------------------------------------------------------------------------------------
-- Main bus planner. Blocks stand in a row along a bus of belts running east; every item that more
-- than the next block needs travels on a bus lane: iron and copper plates from the bus head (west
-- end, where ore columns or, later, trains deliver them), each block's product from just east of
-- that block. A block takes its inputs from the lanes through splitter taps and sends its product
-- onto its own lane. Lanes sit 3 rows apart, so a tap's belt reaches a block on either side by
-- going under the other lanes. Fluids still run on pipes.
local BUS_RAW = {["iron-plate"] = true, ["copper-plate"] = true}
local BUS_PITCH = 3

local function node_extent(node)
  if node.smelter then return -1, 6, -2, 14 end         -- a furnace column; placed near its slot
  local x0, x1, y0, y1 = 0, node.w - 1, 0, node.h - 1
  local function grow(x, y)
    x0, x1, y0, y1 = math.min(x0, x), math.max(x1, x), math.min(y0, y), math.max(y1, y)
  end
  for _, e in ipairs(node.entities) do grow(math.floor(e.x), math.floor(e.y)) end
  for _, pt in ipairs(node.inputs or {}) do grow(pt.x, pt.y) end
  if node.output then grow(node.output.x, node.output.y) end
  for _, o in pairs(node.outputs or {}) do grow(o.x, o.y) end
  for _, o in pairs(node.fluid_outputs or {}) do grow(o.x, o.y) end
  return x0, x1, y0, y1
end

local function bus_layout(graph)
  local nodes, edges = graph.nodes, graph.edges
  local into = {}
  for _, e in ipairs(edges) do
    into[e.to] = into[e.to] or {}
    table.insert(into[e.to], e)
  end
  local order, seen = {}, {}
  local function visit(n)
    if seen[n] then return end
    seen[n] = true
    for _, e in ipairs(into[n] or {}) do if e.from ~= "raw" then visit(e.from) end end
    order[#order + 1] = n
  end
  visit("final")
  -- which edges ride the bus, and on which lane
  local function lane_key(e)
    if e.fluid then return nil end
    if e.from == "raw" then return BUS_RAW[e.item] and ("raw:" .. e.item) or nil end
    return e.from .. "|" .. (e.out or "")
  end
  -- slots: two blocks per slot, one north and one south of the bus (the final block alone, last)
  local feeds = {}
  for _, e in ipairs(edges) do if e.from ~= "raw" then feeds[e.from .. ">" .. e.to] = true end end
  local slots, cur = {}, nil
  for i, n in ipairs(order) do
    -- a block shares its slot only with one it does not feed (a product gets on the bus east of
    -- its block, so its consumers must stand further east)
    local prev = cur and cur.nodes[1]
    if n == "final" or not cur or #cur.nodes == 2 or feeds[prev .. ">" .. n] or feeds[n .. ">" .. prev] then
      cur = {nodes = {}}
      slots[#slots + 1] = cur
    end
    cur.nodes[#cur.nodes + 1] = n
  end
  local L = {nodes = {}, taps = {}, lanes = {}, order = order}
  local X = 4
  local maxN, maxS = 0, 0
  for si, slot in ipairs(slots) do
    -- taps for both blocks first, 2 tiles apart, then the blocks side by side in x
    local taps = {}
    for k, n in ipairs(slot.nodes) do
      local side = (k == 1) and "N" or "S"
      if n == "final" then side = "N" end
      L.nodes[n] = {side = side}
      for _, e in ipairs(into[n] or {}) do
        local key = lane_key(e)
        if key then taps[#taps + 1] = {edge = e, key = key, node = n, side = side} end
      end
    end
    for j, t in ipairs(taps) do
      t.x = X + 2 * (j - 1)
      L.taps[#L.taps + 1] = t
    end
    X = X + 2 * #taps + 2
    local wmax = 0
    for _, n in ipairs(slot.nodes) do
      local x0, x1, y0, y1 = node_extent(graph.nodes[n])
      local info = L.nodes[n]
      info.ex0, info.ex1, info.ey0, info.ey1 = x0, x1, y0, y1
      info.x = X - x0                       -- block origin so its west-most part starts at X
      info.east = X + (x1 - x0)
      wmax = math.max(wmax, x1 - x0 + 1)
      local h = y1 - y0 + 1
      if info.side == "N" then maxN = math.max(maxN, h) else maxS = math.max(maxS, h) end
    end
    X = X + wmax + 3
  end
  L.length = X
  -- lanes: from where the item gets on (bus head or east of its block) to its last tap
  local lanes = {}
  for _, t in ipairs(L.taps) do
    local ln = lanes[t.key]
    if not ln then
      local x0
      if t.key:sub(1, 4) == "raw:" then x0 = 0
      else
        local from = t.edge.from
        x0 = L.nodes[from].east + 2
      end
      ln = {key = t.key, item = t.edge.item, x0 = x0, x1 = t.x, rate = 0, taps = {}}
      lanes[t.key] = ln
      L.lanes[#L.lanes + 1] = ln
    end
    ln.x1 = math.max(ln.x1, t.x + 1)
    ln.rate = ln.rate + (t.edge.rate or 0)
    ln.taps[#ln.taps + 1] = t
  end
  -- rows: lanes that do not overlap in x share a row
  table.sort(L.lanes, function(a, b) return a.x0 < b.x0 end)
  local rows = {}
  for _, ln in ipairs(L.lanes) do
    local r
    for i, last in ipairs(rows) do
      if last < ln.x0 - 3 then r = i break end
    end
    if not r then rows[#rows + 1] = 0; r = #rows end
    rows[r] = ln.x1
    ln.row = r - 1
  end
  L.nrows = #rows
  L.maxN, L.maxS = maxN, maxS
  return L
end

function M.plan_bus(sc, graph, kit)
  M.steps = {}
  if not kit.split then return nil, "a main bus needs splitters (research logistics)" end
  local L = bus_layout(graph)
  if FDA_DEBUG == "busmap" then
    for _, n in ipairs(L.order) do local i = L.nodes[n]; print("NODE", n, i.side, i.x, i.east, i.ey0, i.ey1) end
    for _, ln in ipairs(L.lanes) do print("LANE", ln.key, ln.row, ln.x0, ln.x1, #ln.taps) end
    for _, t in ipairs(L.taps) do print("TAP", t.key, t.node, t.side, t.x, t.edge.port) end
  end
  local busH = BUS_PITCH * math.max(L.nrows, 1)
  local Htot = L.maxN + 6 + busH + 6 + L.maxS
  local Wtot = L.length + 6
  local probe = new_plan(sc)
  local c0 = {sc.center.x - Wtot / 2, sc.center.y - Htot / 2}
  local sites = probe:rect_sites(c0, Wtot, Htot, 120, 0, 8, true)
  if #sites == 0 then return nil, string.format("no clear %dx%d area for the main bus near here", Wtot, Htot) end
  local last_err, errs = "unknown", {}
  -- each site once; a site whose ore columns found no room is tried again with smaller columns
  local queue = {}
  for fi = 1, math.min(#sites, 6) do queue[#queue + 1] = {fi, false} end
  local qi = 0
  while qi < #queue do
    qi = qi + 1
    local fi, split = queue[qi][1], queue[qi][2]
    local ox, oy = sites[fi][2], sites[fi][3]
    local p = new_plan(sc)
    p.pole = kit.pole
    p.tunnel = kit.ug and true or false
    p.pumps = kit.pump
    local pr_site = prof_start()
    local pr = prof_start()
    local ok, err = pcall(function()
      local busY = oy + L.maxN + 6               -- row of lane 0
      local function lane_y(ln) return busY + BUS_PITCH * ln.row end
      local coal_ports, raws, placed = {}, {}, {}
      p.probes = {}
      -- 1. lanes with their splitter taps
      local tap_start = {}
      for _, ln in ipairs(L.lanes) do
        local y = lane_y(ln)
        local tapx = {}
        for _, t in ipairs(ln.taps) do tapx[t.x] = t end
        for x = ln.x0 + 1, ln.x1 do
          local t = tapx[x]
          if t then
            local sy = (t.side == "N") and (y - 1) or (y + 1)
            local si = p:add("splitter", ox + x + 0.5, math.max(y, sy), E)
            -- the tap gets what its block takes, the rest stays on the lane: with an even split a
            -- block downstream gets half of what is left until every belt behind it has filled
            -- ...but a big consumer would take all of a lane while its belts fill and starve the
            -- blocks behind it (v0.8 game tests): it shares evenly; small consumers get priority
            local r = t.edge.rate
            if not (r and ln.rate > 0 and r > 0.3 * ln.rate) then
              p.ents[si].prio = (t.side == "N") and "left" or "right"
            end
            p.forbidden[K(ox + x - 1, sy)] = true          -- nothing may feed the tap side
            local st = {ox + x + 1, sy}
            p.forbidden[K(st[1], st[2])] = true
            tap_start[t] = st
            p.probes[#p.probes + 1] = {"lane:" .. ln.key .. "@" .. x, ox + x - 1, y}
            p.probes[#p.probes + 1] = {"tap:" .. ln.key .. ">" .. t.node, st[1], st[2]}
          elseif x == ln.x1 and kit.ug then
            local idx = p:add("underground-belt", ox + x + 0.5, y + 0.5, E)
            p.ents[idx].ug = "input"
          else
            if not p.occ[K(ox + x, y)] then p:add("transport-belt", ox + x + 0.5, y + 0.5, E) end
          end
        end
        ln.head = {ox + ln.x0, y, E, reserved = {}}
        p.probes[#p.probes + 1] = {"head:" .. ln.key, ox + ln.x0 + 1, y}
        p.probes[#p.probes + 1] = {"end:" .. ln.key, ox + ln.x1, y}
        -- the lane ends in an underground entrance without exit: a plain belt there would side-load
        -- the lane's items into whatever passes in front of it (cable ended up on the copper feed).
        -- No horizontal underground may come close, or it would pair with that entrance.
        if kit.ug then
          for d = 0, 10 do p.ug_axis[K(ox + ln.x1 + d, y)] = "h" end
        else
          p.forbidden[K(ox + ln.x1 + 1, y)] = true
        end
        -- the lane head stays open for the belt that feeds it
        for d = 0, 2 do
          local k = K(ox + ln.x0 - d, y)
          if not p.occ[k] then p.forbidden[k] = true; ln.head.reserved[#ln.head.reserved + 1] = k end
        end
      end
      p.block_at = {ox + 4, busY}
      p.nohoriz = {}
      for x = ox, ox + L.length do
        for y = busY - 2, busY + busH - 1 do
          if (y - busY) % BUS_PITCH ~= 0 then p.nohoriz[K(x, y)] = true end
        end
      end
      prof_note("bus " .. fi .. " lanes", pr); pr = prof_start()
      -- 2. blocks
      for _, n in ipairs(L.order) do
        local node, info = graph.nodes[n], L.nodes[n]
        local by
        if info.side == "N" then by = busY - 5 - info.ey1 else by = busY + busH + 3 - info.ey0 end
        if node.smelter then
          local near = {ox + info.x, info.side == "N" and (busY - 20) or (busY + busH + 4)}
          local sm = p:place_smelter(node, near, kit, nil, node.output)
          if sm.coal then coal_ports[#coal_ports + 1] = {sm.coal, node.output} end
          placed[n] = {ports = {["in"] = sm.port}, out = sm.out}
        else
          local ports_b, out, outs, fouts = p:place_gblock(node, ox + info.x, by)
          placed[n] = {ports = ports_b, out = out, outs = outs, fouts = fouts}
          p.notes[#p.notes + 1] = string.format("%s block (%d machines) at (%d,%d), %s of the bus",
                                                node.product or n, node.machines or 0, ox + info.x, by,
                                                info.side == "N" and "north" or "south")
        end
      end
      prof_note("bus " .. fi .. " blocks", pr); pr = prof_start()
      -- 3. products onto their lanes
      for _, ln in ipairs(L.lanes) do
        if ln.key:sub(1, 4) ~= "raw:" then
          local from, out = ln.key:match("^(.-)|(.*)$")
          local pl = placed[from]
          local src = (out ~= "" and pl.outs and pl.outs[out]) or pl.out
          if not src then fail(from .. ": no output for the bus") end
          p:connect(src, ln.head, from .. " onto the bus")
        end
      end
      -- 4. taps into the blocks
      for _, t in ipairs(L.taps) do
        local port = placed[t.node].ports[t.edge.port]
        if not port then fail(t.node .. " has no port " .. tostring(t.edge.port)) end
        local st = tap_start[t]
        p.forbidden[K(st[1], st[2])] = nil
        p:connect(st, port, t.key .. " to " .. t.node)
        p.probes[#p.probes + 1] = {"port:" .. t.node .. "." .. t.edge.port, port[1], port[2]}
      end
      prof_note("bus " .. fi .. " belts", pr); pr = prof_start()
      -- 5. fluids between blocks, and raw edges that do not ride the bus
      local fj = {}
      for _, e in ipairs(graph.edges) do
        local port = placed[e.to] and placed[e.to].ports[e.port]
        if e.fluid then
          local pl = placed[e.from]
          if fj[e.out] then p:pipe_join(e.out, port, e.out .. " to " .. e.to)
          else
            p:pipe_connect(pl.fouts[e.out], port, e.out, e.out .. " to " .. e.to)
            fj[e.out] = true
          end
        elseif e.from == "raw" and not BUS_RAW[e.item] then
          raws[#raws + 1] = {e, port}
        end
      end
      -- 6. the bus head: one feed per raw lane
      for _, ln in ipairs(L.lanes) do
        if ln.key:sub(1, 4) == "raw:" then
          -- a third more than the blocks need: the bus and its taps hold a lot of plates, and a tap
          -- passes its share on only once its block is full (v0.8c: plates ran short downstream)
          -- one ore column feeds at most ~6 plates/s: more columns side-load onto the lane just
          -- after its head, one from the north and one from the south
          local total = ln.rate * 1.5
          local n = math.min(3, math.max(1, math.ceil(total * 1.2 / 6 - 1e-9)))
          -- smaller columns fit more ore patches (v0.8 game test: no copper site for 10 drills)
          if split then n = math.min(3, n + 1) end
          local feeds = {ln.head}
          local y = ln.head[2]
          if n >= 2 then
            feeds[2] = {ox + ln.x0 + 2, y - 1, S, reserved = {}}
            feeds[2].alt = {ox + ln.x0 + 2, y + 1, N, reserved = {}}   -- or from the south
          end
          if n >= 3 then feeds[3] = {ox + ln.x0 + 2, y + 1, N, reserved = {}} end
          for i, f in ipairs(feeds) do
            if i > 1 then
              for _, g in ipairs({f, f.alt}) do
                p.forbidden[K(g[1], g[2])] = nil
                p.nohoriz[K(g[1], g[2])] = nil
              end
            end
            raws[#raws + 1] = {{to = "bus", item = ln.item, rate = total / n, from = "raw"}, f}
          end
        end
      end
      p.notes[#p.notes + 1] = string.format("main bus: %d lanes on %d rows, %d tiles long, %d taps",
                                            #L.lanes, L.nrows, L.length, #L.taps)
      finish_plan(p, raws, kit, coal_ports, "bus " .. fi, pr)
    end)
    prof_note("bus " .. fi .. " total" .. (ok and "" or (" FAIL " .. tostring(type(err) == "table" and err.msg or err))), pr_site)
    if ok then return p end
    if type(err) ~= "table" or not err.fda then error(err) end
    last_err = err.msg
    errs[#errs + 1] = string.format("site %d%s (%d,%d): %s", fi, split and "s" or "", ox, oy, err.msg)
    if not split and err.msg:find("large enough", 1, true) then table.insert(queue, qi + 1, {fi, true}) end
    if FDA_DEBUG then print("BUSFAIL", errs[#errs]) end
    if FDA_DEBUG == "busmap" and fi == 1 then
      local ch = {["transport-belt"] = "=", splitter = "S", ["underground-belt"] = "u", ["assembling-machine-2"] = "A",
                  ["fast-inserter"] = "i", ["long-handed-inserter"] = "L", ["medium-electric-pole"] = "+",
                  ["chemical-plant"] = "C", ["oil-refinery"] = "R", pipe = "p", ["pipe-to-ground"] = "q",
                  ["electric-furnace"] = "F", ["wooden-chest"] = "c", ["iron-chest"] = "c"}
      local f = io.open("/tmp/busmap.txt", "w")
      for y = oy - 2, oy + Htot + 2 do
        local r = {}
        for x = ox - 10, ox + Wtot do
          local k = K(x, y)
          local c = "."
          if p.occ[k] then c = ch[p.ents[p.occ[k]].name] or "?" elseif p.forbidden[k] then c = "x" end
          r[#r + 1] = c
        end
        f:write(string.format("%4d ", y) .. table.concat(r) .. "\n")
      end
      f:close()
    end
  end
  return nil, last_err .. (#errs > 1 and (" | " .. table.concat(errs, " | ")) or "")
end

function M.plan_circuit_factory(sc, opts) return M.plan_factory(sc, "electronic-circuit", opts) end

return M
