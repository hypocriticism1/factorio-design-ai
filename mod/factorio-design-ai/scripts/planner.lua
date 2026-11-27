-- In-game port of factorio_design.sim.planner (Python), validated on 5 random maps in Factorio 2.1.25.
-- Plans, around a centre point: an iron and a copper mining column (drills on ore, belt between them),
-- each continuing into a smelting column (inserter -> electric furnace -> inserter -> belt), the
-- electronic-circuit block, A*-routed plate belts, an optional solar + accumulator field, and the
-- electric pole network. The result is a list of entities; apply.lua places them.
local BLOCKS = require("scripts.blocks")

local M = {}

local N, E, S, W = 0, 4, 8, 12
local REACH = {["medium-electric-pole"] = 9, ["substation"] = 18}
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
              radius = radius, removable = 0, enemies = 0}
  for _, e in pairs(surface.find_entities_filtered{area = area, type = "resource"}) do
    local n = e.name
    if n == "iron-ore" or n == "copper-ore" then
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
    sc.blocked[K(t.position.x, t.position.y)] = "water"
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
  return setmetatable({sc = sc, ents = {}, occ = {}, forbidden = {}, notes = {}}, Plan)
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

function Plan:can(name, cx, cy, dir)
  local w, h = esize(name, dir or 0)
  return self:free_rect(round(cx - w / 2), round(cy - h / 2), w, h)
end

function Plan:add(name, cx, cy, dir, recipe)
  dir = dir or 0
  local w, h = esize(name, dir)
  local x0, y0 = round(cx - w / 2), round(cy - h / 2)
  if not self:free_rect(x0, y0, w, h) then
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
  local ents, occ, forb, notes = {}, {}, {}, {}
  for i, e in ipairs(self.ents) do ents[i] = e end
  for k, v in pairs(self.occ) do occ[k] = v end
  for k, v in pairs(self.forbidden) do forb[k] = v end
  for i, n in ipairs(self.notes) do notes[i] = n end
  return {ents, occ, forb, notes}
end

function Plan:restore(s)
  self.ents, self.occ, self.forbidden, self.notes = s[1], s[2], s[3], s[4]
end

local function fail(msg) error({fda = true, msg = msg}) end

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
local function mining_score(tiles, bx, y0, pairs)
  local worst = nil
  for k = 0, pairs - 1 do
    for _, cx in ipairs({bx - 1.5, bx + 2.5}) do
      local cy = y0 + 3 * k + 1.5
      local n = 0
      for x = math.floor(cx - 2.5), math.floor(cx + 2.5) - 1 do
        for y = math.floor(cy - 2.5), math.floor(cy + 2.5) - 1 do
          local a = tiles[K(x, y)]
          if a and a > 0 then n = n + 1 end
        end
      end
      if n < 12 then return nil end
      if not worst or n < worst then worst = n end
    end
  end
  return worst
end

function Plan:layout_free(bx, y0, pairs, furnaces)
  local yf = y0 + 3 * pairs
  for x = bx - 5, bx + 7 do
    for y = y0, yf + 3 * furnaces + 1 do
      local k = K(x, y)
      if self.sc.blocked[k] or self.occ[k] then return false end
    end
  end
  return true
end

function Plan:mining_smelting(ore, pairs, furnaces, rank)
  local tiles = self.sc.ore[ore]
  local box = self.sc.ore_box[ore]
  if not tiles then fail("no " .. ore .. " within the scanned radius") end
  local c = self.sc.center
  -- ore coverage does not depend on the plan: score once per scan
  self.sc.score_cache = self.sc.score_cache or {}
  local ck = ore .. ":" .. pairs
  local sites = self.sc.score_cache[ck]
  if not sites then
    sites = {}
    for bx = box[1], box[3] do
      for y0 = box[2] - 2, box[4] do
        local score = mining_score(tiles, bx, y0, pairs)
        if score then sites[#sites + 1] = {bx, y0, score} end
      end
    end
    self.sc.score_cache[ck] = sites
  end
  local cands = {}
  for _, st in ipairs(sites) do
    local bx, y0, score = st[1], st[2], st[3]
    if self:layout_free(bx, y0, pairs, furnaces) then
      cands[#cands + 1] = {math.min(score, 25), math.sqrt((bx - c.x) ^ 2 + (y0 - c.y) ^ 2), bx, y0}
    end
  end
  if #cands == 0 then fail("no free " .. ore .. " site large enough (" .. 2 * pairs .. " drills)") end
  table.sort(cands, function(a, b)
    if a[1] ~= b[1] then return a[1] > b[1] end
    if a[2] ~= b[2] then return a[2] < b[2] end
    if a[3] ~= b[3] then return a[3] < b[3] end
    return a[4] < b[4]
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
  return self:place_column(ore, pick[3], pick[4], pairs, furnaces)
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
  while true do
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

function Plan:route(start, goal, limit)
  if not self:free_tile(start[1], start[2]) or not self:free_tile(goal[1], goal[2]) then return nil end
  limit = limit or 200000
  local sk, gk = K(start[1], start[2]), K(goal[1], goal[2])
  local dirs4 = {{1, 0}, {-1, 0}, {0, 1}, {0, -1}}
  local bx0, bx1 = math.min(start[1], goal[1]) - 30, math.max(start[1], goal[1]) + 30
  local by0, by1 = math.min(start[2], goal[2]) - 30, math.max(start[2], goal[2]) + 30
  -- fast fail: if either end sits in a small closed pocket that does not contain the other end,
  -- A* would search the whole box for nothing (same result, much faster)
  for _, ab in ipairs({{goal, sk}, {start, gk}}) do
    local a, bkey = ab[1], ab[2]
    local seen, n, todo = {[K(a[1], a[2])] = true}, 1, {a}
    while #todo > 0 and n <= 600 do
      local t = table.remove(todo)
      for _, d in ipairs(dirs4) do
        local x, y = t[1] + d[1], t[2] + d[2]
        local k = K(x, y)
        if not seen[k] and x >= bx0 and x <= bx1 and y >= by0 and y <= by1 and self:free_tile(x, y) then
          seen[k] = true
          n = n + 1
          todo[#todo + 1] = {x, y}
        end
      end
    end
    if #todo == 0 and n <= 600 and not seen[bkey] then return nil end
  end
  local came, g, pos = {[sk] = false}, {[sk] = 0}, {[sk] = start}
  local open = {}
  heap_push(open, 0, sk, start[1], start[2])
  local seen = 1
  local dirs = dirs4  -- A* searches only the box around start and goal
  while #open > 0 and seen < limit do
    local cur = heap_pop(open)[2]
    if cur == gk then break end
    local p = pos[cur]
    local prev = came[cur] and pos[came[cur]]
    for _, d in ipairs(dirs) do
      local nx, ny = p[1] + d[1], p[2] + d[2]
      local nk = K(nx, ny)
      if nx >= bx0 and nx <= bx1 and ny >= by0 and ny <= by1 and came[nk] == nil and self:free_tile(nx, ny) then
        local turn = (prev and (p[1] - prev[1] ~= d[1] or p[2] - prev[2] ~= d[2])) and 0.2 or 0
        g[nk] = g[cur] + 1 + turn
        came[nk] = cur
        pos[nk] = {nx, ny}
        seen = seen + 1
        heap_push(open, g[nk] + math.abs(goal[1] - nx) + math.abs(goal[2] - ny), nk, nx, ny)
      end
    end
  end
  if came[gk] == nil then return nil end
  local path, k = {}, gk
  while k do
    table.insert(path, 1, pos[k])
    k = came[k]
  end
  return path
end

function Plan:lay_belt(path, last_dir)
  local dmap = {["1,0"] = E, ["-1,0"] = W, ["0,1"] = S, ["0,-1"] = N}
  for i, t in ipairs(path) do
    local d = last_dir
    if i < #path then d = dmap[(path[i + 1][1] - t[1]) .. "," .. (path[i + 1][2] - t[2])] end
    self:add("transport-belt", t[1] + 0.5, t[2] + 0.5, d)
  end
  for i = 1, #path, 7 do
    local x, y = path[i][1], path[i][2]
    for _, o in ipairs({{0, -1}, {0, 1}, {-1, 0}, {1, 0}, {1, 1}, {-1, -1}}) do
      if self:can("medium-electric-pole", x + o[1] + 0.5, y + o[2] + 0.5) then
        self:add("medium-electric-pole", x + o[1] + 0.5, y + o[2] + 0.5)
        break
      end
    end
  end
end

---------------------------------------------------------------------------- power
local LOAD_KW = {["electric-mining-drill"] = 90, ["electric-furnace"] = 180, ["assembling-machine-2"] = 150,
                 ["fast-inserter"] = 15}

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
    local steps = math.ceil(best[1] / 8)
    for s = 1, steps - 1 do
      local tx = ea.x + (eb.x - ea.x) * s / steps
      local ty = ea.y + (eb.y - ea.y) * s / steps
      local placed = false
      for r = 0, 2 do
        for ox = -r, r do
          for oy = -r, r do
            local px, py = math.floor(tx) + ox + 0.5, math.floor(ty) + oy + 0.5
            if not placed and self:can("medium-electric-pole", px, py) then
              self:add("medium-electric-pole", px, py)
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
M.products = {}
for name, b in pairs(BLOCKS) do M.products[name] = b.rate_per_min end

-- recipes the product's block uses (all must be unlocked for the force, or its machines sit idle)
function M.recipes(product)
  local seen, list = {}, {}
  for _, e in ipairs((BLOCKS[product] or {entities = {}}).entities) do
    if e.recipe and not seen[e.recipe] then seen[e.recipe] = true; list[#list + 1] = e.recipe end
  end
  return list
end

-- product: key of scripts/blocks.lua; opts: {solar = true|false}
function M.plan_factory(sc, product, opts)
  opts = opts or {}
  local block = BLOCKS[product or "electronic-circuit"]
  if not block then return nil, "unknown product " .. tostring(product) end
  local last_err = "unknown"
  local specs = {{"iron-ore", block.mining["iron-ore"][1], block.mining["iron-ore"][2]},
                 {"copper-ore", block.mining["copper-ore"][1], block.mining["copper-ore"][2]}}
  for attempt = 0, 1 do
    for rank = 0, 3 do
      for order = 0, 1 do
        local p = new_plan(sc)
        local ok, err = pcall(function()
          local outs = {}
          local seq = order == 0 and {specs[1], specs[2]} or {specs[2], specs[1]}
          for k, s in ipairs(seq) do
            outs[s[1]] = p:mining_smelting(s[1], s[2], s[3], k == 1 and rank or 0)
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
              local lens = {}
              for _, ore in ipairs({"iron-ore", "copper-ore"}) do
                local g = ports[ore]
                local path = p:route(outs[ore], {g[1], g[2]})
                if not path then fail("no " .. ore .. " belt path") end
                p:lay_belt(path, g[3])
                lens[#lens + 1] = #path
              end
              p.notes[#p.notes + 1] = string.format("belts: iron %d tiles, copper %d tiles", lens[1], lens[2])
              p.block_at = {c[2], c[3]}
            end)
            if okb then done = true break end
            p:restore(snap)
            if type(eb) ~= "table" or not eb.fda then error(eb) end
            last_err = eb.msg
          end
          if not done then fail("no block site with routable belts (" .. last_err .. ")") end
          if opts.solar ~= false then p:solar_field({p.block_at[1] + 5, p.block_at[2] + 5}) end
          p.wire_list = p:wires()
        end)
        if ok then return p end
        if type(err) == "table" and err.fda then last_err = err.msg else error(err) end
      end
    end
  end
  return nil, last_err
end

function M.plan_circuit_factory(sc, opts) return M.plan_factory(sc, "electronic-circuit", opts) end

return M
