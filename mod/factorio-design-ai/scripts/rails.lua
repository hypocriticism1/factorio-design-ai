-- Rail geometry for Factorio 2 (measured in game, railprobe v1): every rail piece with its two
-- ends. An end is {x, y, d}: where the piece ends and the direction (0..15) pointing out of it. Two
-- pieces join where one ends at (x, y, d) and the other at (x, y, d + 8). Pieces may be moved by
-- even offsets only (the 2x2 rail grid).
local M = {}

-- name, direction, centre x, centre y, end a {x, y, d}, end b {x, y, d}
local PIECES = {
  {"straight-rail", 0, 1, 1, {1, 0, 0}, {1, 2, 8}},
  {"straight-rail", 2, 0, 0, {-1, 1, 10}, {1, -1, 2}},
  {"straight-rail", 4, 1, 1, {2, 1, 4}, {0, 1, 12}},
  {"straight-rail", 6, 0, 0, {-1, -1, 14}, {1, 1, 6}},
  {"half-diagonal-rail", 0, 1, 1, {2, 3, 7}, {0, -1, 15}},
  {"half-diagonal-rail", 2, 1, 1, {0, 3, 9}, {2, -1, 1}},
  {"half-diagonal-rail", 4, 1, 1, {-1, 2, 11}, {3, 0, 3}},
  {"half-diagonal-rail", 6, 1, 1, {-1, 0, 13}, {3, 2, 5}},
  {"curved-rail-a", 0, 1, 0, {1, 2, 8}, {0, -3, 15}},
  {"curved-rail-a", 2, 1, 0, {1, 2, 8}, {2, -3, 1}},
  {"curved-rail-a", 4, 0, 1, {-2, 1, 12}, {3, 0, 3}},
  {"curved-rail-a", 6, 0, 1, {-2, 1, 12}, {3, 2, 5}},
  {"curved-rail-a", 8, 1, 0, {1, -2, 0}, {2, 3, 7}},
  {"curved-rail-a", 10, 1, 0, {1, -2, 0}, {0, 3, 9}},
  {"curved-rail-a", 12, 0, 1, {2, 1, 4}, {-3, 2, 11}},
  {"curved-rail-a", 14, 0, 1, {2, 1, 4}, {-3, 0, 13}},
  {"curved-rail-b", 0, 1, 1, {2, 3, 7}, {-1, -1, 14}},
  {"curved-rail-b", 2, 1, 1, {0, 3, 9}, {3, -1, 2}},
  {"curved-rail-b", 4, 1, 1, {-1, 2, 11}, {3, -1, 2}},
  {"curved-rail-b", 6, 1, 1, {-1, 0, 13}, {3, 3, 6}},
  {"curved-rail-b", 8, 1, 1, {0, -1, 15}, {3, 3, 6}},
  {"curved-rail-b", 10, 1, 1, {2, -1, 1}, {-1, 3, 10}},
  {"curved-rail-b", 12, 1, 1, {3, 0, 3}, {-1, 3, 10}},
  {"curved-rail-b", 14, 1, 1, {3, 2, 5}, {-1, -1, 14}},
}
M.PIECES = PIECES

-- pieces by the direction of the end they attach with: BY_IN[d] = {{piece, in_end, out_end}}
local BY_IN = {}
for _, p in ipairs(PIECES) do
  for _, ab in ipairs({{p[5], p[6]}, {p[6], p[5]}}) do
    local a = ab[1]
    BY_IN[a[3]] = BY_IN[a[3]] or {}
    table.insert(BY_IN[a[3]], {p, ab[1], ab[2]})
  end
end

-- unit vectors of the 16 directions (only 0, 4, 8, 12 are used for stations)
local U = {[0] = {0, -1}, [4] = {1, 0}, [8] = {0, 1}, [12] = {-1, 0}}
M.U = U

-- tiles a piece covers (its centre line, sampled, widened by `w` tiles to each side)
function M.footprint(p, tx, ty, w)
  w = w or 1
  local pts = {{p[5][1], p[5][2]}, {p[3], p[4]}, {p[6][1], p[6][2]}}
  local tiles, seen = {}, {}
  for i = 1, 2 do
    local a, b = pts[i], pts[i + 1]
    local n = math.max(2, math.ceil(math.max(math.abs(b[1] - a[1]), math.abs(b[2] - a[2])) * 2))
    for k = 0, n do
      local x = a[1] + (b[1] - a[1]) * k / n + tx
      local y = a[2] + (b[2] - a[2]) * k / n + ty
      for ox = math.floor(x - w), math.ceil(x + w) - 1 do
        for oy = math.floor(y - w), math.ceil(y + w) - 1 do
          local key = ox .. "," .. oy
          if not seen[key] then seen[key] = true; tiles[#tiles + 1] = {ox, oy} end
        end
      end
    end
  end
  return tiles
end

-- footprints are the same for every placement of a piece: cache them relative to (0, 0)
local FOOT = {}
local function foot(p)
  local f = FOOT[p]
  if not f then f = M.footprint(p, 0, 0, 1); FOOT[p] = f end
  return f
end

local function heap_push(h, item)
  h[#h + 1] = item
  local i = #h
  while i > 1 do
    local q = math.floor(i / 2)
    if h[q][1] <= h[i][1] then break end
    h[q], h[i] = h[i], h[q]
    i = q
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
      if l <= #h and h[l][1] < h[m][1] then m = l end
      if r <= #h and h[r][1] < h[m][1] then m = r end
      if m == i then break end
      h[m], h[i] = h[i], h[m]
      i = m
    end
  end
  return top
end

local function skey(x, y, d) return ((x + 100000) * 200003 + (y + 100000)) * 16 + d end

-- A* from `start` (an end {x, y, d}: leave it heading d) to `goal` (arrive there heading goal[3]).
-- free(x, y) says whether a tile may carry rail. Returns a list of {name, x, y, dir} or nil.
function M.route(start, goal, free, opts)
  opts = opts or {}
  local limit = opts.limit or 400000
  local wh = opts.weight or 1.6
  local gx, gy, gd = goal[1], goal[2], goal[3]
  local function h(x, y) return math.sqrt((gx - x) ^ 2 + (gy - y) ^ 2) * wh end
  local open = {{h(start[1], start[2]), 0, start[1], start[2], start[3]}}
  local g = {[skey(start[1], start[2], start[3])] = 0}
  local came = {}
  local n = 0
  local ok_cache = {}
  local function fits(p, tx, ty)
    local k = p[1] .. p[2] .. ":" .. tx .. "," .. ty
    local v = ok_cache[k]
    if v == nil then
      v = true
      for _, t in ipairs(foot(p)) do
        if not free(t[1] + tx, t[2] + ty) then v = false break end
      end
      ok_cache[k] = v
    end
    return v
  end
  while #open > 0 do
    local cur = heap_pop(open)
    local cx, cy, cd, cg = cur[3], cur[4], cur[5], cur[2]
    local ck = skey(cx, cy, cd)
    if cg <= (g[ck] or math.huge) then
      if cx == gx and cy == gy and cd == gd then
        local path, k = {}, ck
        while came[k] do path[#path + 1] = came[k][2]; k = came[k][1] end
        local out = {}
        for i = #path, 1, -1 do out[#out + 1] = path[i] end
        return out
      end
      n = n + 1
      if n > limit then return nil, "rail route search gave up" end
      for _, c in ipairs(BY_IN[(cd + 8) % 16] or {}) do
        local p, a, b = c[1], c[2], c[3]
        local tx, ty = cx - a[1], cy - a[2]
        if tx % 2 == 0 and ty % 2 == 0 and fits(p, tx, ty) then
          local nx, ny, nd = b[1] + tx, b[2] + ty, b[3]
          local len = math.sqrt((b[1] - a[1]) ^ 2 + (b[2] - a[2]) ^ 2)
          if p[1] ~= "straight-rail" then len = len * 1.5 + 3 end   -- few, gentle turns
          local ng = cg + len
          local nk = skey(nx, ny, nd)
          if ng < (g[nk] or math.huge) then
            g[nk] = ng
            came[nk] = {ck, {name = p[1], x = p[3] + tx, y = p[4] + ty, dir = p[2], piece = p, tx = tx, ty = ty}}
            heap_push(open, {ng + h(nx, ny), ng, nx, ny, nd})
          end
        end
      end
    end
  end
  return nil, "no rail route"
end

-- A dead-end station: straight track from its open end O = {x, y} going `d` (0, 4, 8, 12) for 30
-- tiles. Trains arrive heading d and stop at a stop on their right. Returns the rails, the stop
-- {x, y, dir}, where the three cars stand (front locomotive, fluid wagon, rear locomotive) and the
-- route end {x, y, d} to join: leave the station heading d + 8 from O.
local LEN = 15            -- straight rails (2 tiles each)
function M.station(ox, oy, d)
  local u = U[d]
  local right = {-u[2], u[1]}
  local rails = {}
  -- straight piece of this axis: its centre is one tile from its end along d
  local sd = (d == 0 or d == 8) and 0 or 4
  for k = 0, LEN - 1 do
    rails[#rails + 1] = {name = "straight-rail", x = ox + u[1] * (1 + 2 * k), y = oy + u[2] * (1 + 2 * k), dir = sd}
  end
  -- the stop beside a rail centre 4 tiles before the dead end
  local sx, sy = ox + u[1] * (2 * LEN - 3), oy + u[2] * (2 * LEN - 3)
  local stop = {x = sx + right[1] * 2, y = sy + right[2] * 2, dir = d}
  local cars = {}
  for i, off in ipairs({3, 10, 17}) do
    cars[i] = {x = sx - u[1] * off, y = sy - u[2] * off}
  end
  return {rails = rails, stop = stop, cars = cars, open = {ox, oy, (d + 8) % 16}, u = u, right = right,
          dead = {ox + u[1] * 2 * LEN, oy + u[2] * 2 * LEN}}
end

return M
