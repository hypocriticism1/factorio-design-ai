-- Automated test for the factorio-design-ai mod. Run a fresh map with --benchmark:
-- tick 2: plan through the mod's remote interface (centre 0,0) and apply it;
--         fda_mode.lua returns {mode = "ghost"|"instant", product = <item>};
--         ghost mode is followed by replacing robots: trees marked for deconstruction are removed
--         and all ghosts revived, so recipes/wires carried by the ghosts are what gets tested.
-- then every 3600 ticks: production statistics + machine status counts -> fda-modtest.txt
local ok_cfg, CFG = pcall(require, "fda_mode")
local ok_rails, RAILS = pcall(require, "__factorio-design-ai__/scripts/rails")
if not ok_cfg or type(CFG) ~= "table" then CFG = {mode = "instant", product = "electronic-circuit"} end
local MODE, PRODUCT, RESEARCH, POWER = CFG.mode, CFG.product, CFG.research or "all", CFG.power or "steam"
-- research states a player could be in when using the mod
local TECHS = {
  early = {"steam-power", "electronics", "automation-science-pack", "automation", "electric-mining-drill",
           "logistic-science-pack", "logistics"},
  mid = {"steam-power", "electronics", "automation-science-pack", "automation", "electric-mining-drill",
         "logistic-science-pack", "logistics", "automation-2", "fast-inserter", "steel-processing",
         "electric-energy-distribution-1", "advanced-material-processing",
         "military", "military-2", "stone-wall", "military-science-pack",
         "oil-processing", "plastics", "sulfur-processing", "fluid-handling",
         "advanced-circuit", "engine", "chemical-science-pack",
         "railway", "productivity-module", "advanced-material-processing-2", "production-science-pack",
         "advanced-oil-processing", "lubricant", "battery", "electric-engine", "robotics", "processing-unit",
         "low-density-structure", "utility-science-pack", "fluid-wagon", "automated-rail-transportation"},
}
TECHS.midbots = {}
for _, t in ipairs(TECHS.mid) do TECHS.midbots[#TECHS.midbots + 1] = t end
for _, t in ipairs({"construction-robotics", "solar-energy", "electric-energy-accumulators", "cliff-explosives", "electric-energy-distribution-2"}) do
  TECHS.midbots[#TECHS.midbots + 1] = t
end
local STAT_EVERY = 3600
local ROBOTS = 300
local ITEMS = {"iron-ore", "copper-ore", "iron-plate", "copper-plate", "copper-cable", "electronic-circuit",
               "iron-gear-wheel", "transport-belt", "inserter", "automation-science-pack", "logistic-science-pack", "coal",
               "military-science-pack", "piercing-rounds-magazine", "grenade", "stone-wall", "steel-plate",
               "stone-brick", "firearm-magazine", "stone", "plastic-bar", "sulfur",
               "pipe", "engine-unit", "advanced-circuit", "chemical-science-pack",
               "rail", "iron-stick", "productivity-module", "electric-furnace", "production-science-pack",
               "battery", "engine-unit", "electric-engine-unit", "flying-robot-frame", "processing-unit",
               "low-density-structure", "utility-science-pack"}
local F = "fda-modtest.txt"

local function out(t, append) helpers.write_file(F, t, append) end

local function status_name(code)
  for k, v in pairs(defines.entity_status) do if v == code then return k end end
  return tostring(code)
end

---------------------------------------------------------------------------- rail probe
-- MODE "railprobe": dump Factorio 2 rail geometry (where each rail piece's ends are) and test a
-- two-station train with a fluid wagon (stops, pumps, schedule) on a cleared strip.
local function clear_box(s, x0, y0, x1, y1)
  s.request_to_generate_chunks({(x0 + x1) / 2, (y0 + y1) / 2}, math.ceil(math.max(x1 - x0, y1 - y0) / 64) + 1)
  s.force_generate_chunk_requests()
  for _, e in pairs(s.find_entities_filtered{area = {{x0, y0}, {x1, y1}}}) do
    if e.type ~= "character" then pcall(function() e.destroy() end) end
  end
  local tiles = {}
  for x = x0, x1 - 1 do for y = y0, y1 - 1 do tiles[#tiles + 1] = {name = "grass-1", position = {x, y}} end end
  s.set_tiles(tiles)
end

local function rail_probe()
  local s = game.surfaces.nauvis
  local force = game.forces.player
  out("MODE\trailprobe\tmod=" .. tostring(remote.call("factorio-design-ai", "version")) .. "\n", false)
  local X, Y = 2000, 2000
  clear_box(s, X - 20, Y - 20, X + 20, Y + 20)
  for _, name in ipairs({"straight-rail", "half-diagonal-rail", "curved-rail-a", "curved-rail-b"}) do
    for d = 0, 15 do
      local placed
      for _, o in ipairs({{0, 0}, {1, 1}, {0.5, 0.5}, {1, 0}, {0, 1}}) do
        local ok, e = pcall(s.create_entity, {name = name, position = {X + o[1], Y + o[2]}, direction = d, force = force})
        if ok and e then placed = e break end
      end
      if placed then
        local line = string.format("RAIL\t%s\t%d\tdir=%d\tpos=%.2f,%.2f", name, d, placed.direction,
                                   placed.position.x - X, placed.position.y - Y)
        for _, rd in ipairs({"front", "back"}) do
          local ok, txt = pcall(function()
            local re = placed.get_rail_end(defines.rail_direction[rd])
            local l = re.location
            return string.format("\t%s=%.2f,%.2f,%d", rd, l.position.x - X, l.position.y - Y, l.direction)
          end)
          line = line .. (ok and txt or ("\t" .. rd .. "=ERR " .. tostring(txt)))
        end
        local okb, bb = pcall(function() local b = placed.bounding_box
          return string.format("\tbb=%.2f,%.2f,%.2f,%.2f", b.left_top.x - X, b.left_top.y - Y, b.right_bottom.x - X, b.right_bottom.y - Y) end)
        out(line .. (okb and bb or "") .. "\n", true)
        placed.destroy()
      else
        out(string.format("RAIL\t%s\t%d\tnone\n", name, d), true)
      end
    end
  end
  -- a straight north-south line with a stop at each end and a two-headed train with a fluid wagon
  local TX, TY = 3000, 0
  clear_box(s, TX - 20, TY - 80, TX + 20, TY + 80)
  local r0
  for _, o in ipairs({{0, 0}, {1, 1}, {1, 0}, {0, 1}}) do
    local ok, e = pcall(s.create_entity, {name = "straight-rail", position = {TX + o[1], TY + o[2]}, direction = 0, force = force})
    if ok and e then r0 = e break end
  end
  if not r0 then out("TRAIN\tno rail\n", true) return end
  local rx, ry = r0.position.x, r0.position.y
  local n = 0
  for y = ry - 70, ry + 70, 2 do
    local ok, e = pcall(s.create_entity, {name = "straight-rail", position = {rx, y}, direction = 0, force = force})
    if ok and e then n = n + 1 end
  end
  out(string.format("TRAIN\trail x=%.2f y=%.2f placed=%d\n", rx, ry, n), true)
  -- stops: northbound trains stop at a stop east of the rail (facing north); southbound west
  local stops = {}
  for _, c in ipairs({{"A", 0, ry - 60, {2, 1.5, 2.5, 1}}, {"B", 8, ry + 60, {-2, -1.5, -2.5, -1}}}) do
    for _, dx in ipairs(c[4]) do
      local ok, e = pcall(s.create_entity, {name = "train-stop", position = {rx + dx, c[3]}, direction = c[2], force = force})
      if ok and e then
        e.backer_name = "FDA-" .. c[1]
        stops[c[1]] = e
        local rail = e.connected_rail
        out(string.format("STOP\t%s\tdx=%.1f\tpos=%.2f,%.2f\tdir=%d\trail=%s\n", c[1], dx, e.position.x - rx, e.position.y - ry,
                          e.direction, rail and string.format("%.2f,%.2f", rail.position.x - rx, rail.position.y - ry) or "nil"), true)
        break
      else
        out(string.format("STOPFAIL\t%s\tdx=%.1f\t%s\n", c[1], dx, tostring(e)), true)
      end
    end
  end
  -- train at the middle: locomotive facing north, fluid wagon, locomotive facing south
  local cars = {}
  for i, c in ipairs({{"locomotive", 0}, {"fluid-wagon", 0}, {"locomotive", 8}}) do
    local ok, e = pcall(s.create_entity, {name = c[1], position = {rx, ry + (i - 1) * 7}, direction = c[2], force = force})
    if ok and e then
      cars[i] = e
      if c[1] == "locomotive" then e.insert{name = "coal", count = 50} end
      out(string.format("CAR\t%s\tpos=%.2f,%.2f\tori=%.3f\n", c[1], e.position.x - rx, e.position.y - ry, e.orientation), true)
    else
      out(string.format("CARFAIL\t%s\t%s\n", c[1], tostring(e)), true)
    end
  end
  local train = cars[1] and cars[1].train
  if not train then out("TRAIN\tno train\n", true) return end
  out(string.format("TRAIN\tcarriages=%d\tfront_forward=%d\tback=%d\n", #train.carriages,
                    #(train.locomotives.front_movers or {}), #(train.locomotives.back_movers or {})), true)
  -- pumps beside the fluid wagon: which spots reach it
  local w = cars[2]
  if w then
    pcall(function() w.insert_fluid{name = "crude-oil", amount = 25000} end)
    for _, side in ipairs({{1, 12}, {-1, 4}}) do
      for dy = -4, 4 do
        for _, dx in ipairs({1.5, 2, 2.5}) do
          local px, py = w.position.x + side[1] * dx, w.position.y + dy + 0.5
          local ok, p = pcall(s.create_entity, {name = "pump", position = {px, py}, direction = side[2], force = force})
          if ok and p then
            local tgt
            pcall(function() tgt = p.pump_rail_target end)
            out(string.format("PUMP\tside=%d\tdx=%.1f\tdy=%d\tpos=%.2f,%.2f\ttarget=%s\n", side[1], dx, dy,
                              p.position.x - w.position.x, p.position.y - w.position.y, tgt and tgt.name or "nil"), true)
            p.destroy()
          end
        end
      end
    end
  end
  -- schedule A <-> B, waiting 2 s at each
  local recs = {{station = "FDA-A", wait_conditions = {{type = "time", ticks = 120, compare_type = "or"}}},
                {station = "FDA-B", wait_conditions = {{type = "time", ticks = 120, compare_type = "or"}}}}
  local ok1, e1 = pcall(function() train.schedule = {current = 1, records = recs} end)
  out("SCHED\tschedule=" .. tostring(ok1) .. "\t" .. tostring(e1) .. "\n", true)
  if not ok1 then
    local ok2, e2 = pcall(function()
      local sch = train.get_schedule()
      for _, r in ipairs(recs) do sch.add_record{station = r.station, wait_conditions = r.wait_conditions} end
    end)
    out("SCHED\tget_schedule=" .. tostring(ok2) .. "\t" .. tostring(e2) .. "\n", true)
  end
  train.manual_mode = false
  storage.probe_train = train
  storage.probe_t0 = game.tick
  storage.probe_rx, storage.probe_ry = rx, ry
end

-- MODE "railprobe2": a routed line (curves included) between two dead-end stations built from the
-- mod's rail geometry; a two-headed train with a fluid wagon runs between them. Pumps on both sides
-- of the wagon at station B (which ones pull fluid out), and a chest + inserter refuelling the
-- locomotive there.
local function rail_probe2()
  local R = RAILS
  local s = game.surfaces.nauvis
  local force = game.forces.player
  out("MODE\trailprobe2\tmod=" .. tostring(remote.call("factorio-design-ai", "version")) .. "\n", false)
  local X, Y = 5000, 0
  clear_box(s, X - 40, Y - 140, X + 180, Y + 120)
  local A = R.station(X + 1, Y + 40, 8)
  local B = R.station(X + 100, Y - 81, 4)
  local path, err = R.route(A.open, {B.open[1], B.open[2], (B.open[3] + 8) % 16}, function() return true end)
  if not path then out("ROUTE\tfail\t" .. tostring(err) .. "\n", true) return end
  local placed, failed = 0, 0
  local function rail(r)
    local ok, e = pcall(s.create_entity, {name = r.name, position = {r.x, r.y}, direction = r.dir, force = force})
    if ok and e then
      placed = placed + 1
      if math.abs(e.position.x - r.x) > 0.01 or math.abs(e.position.y - r.y) > 0.01 then
        out(string.format("SNAP\t%s\t%d\t%.1f,%.1f -> %.1f,%.1f\n", r.name, r.dir, r.x - X, r.y - Y, e.position.x - X, e.position.y - Y), true)
      end
    else
      failed = failed + 1
      out(string.format("RAILFAIL\t%s\t%d\t%.1f,%.1f\t%s\n", r.name, r.dir, r.x - X, r.y - Y, tostring(e)), true)
    end
  end
  for _, st in ipairs({A, B}) do for _, r in ipairs(st.rails) do rail(r) end end
  for _, r in ipairs(path) do rail(r) end
  out(string.format("ROUTE\tpieces=%d\tplaced=%d\tfailed=%d\n", #path, placed, failed), true)
  local stops = {}
  for name, st in pairs({A = A, B = B}) do
    local ok, e = pcall(s.create_entity, {name = "train-stop", position = {st.stop.x, st.stop.y}, direction = st.stop.dir, force = force})
    if ok and e then
      e.backer_name = "FDA2-" .. name
      stops[name] = e
      out(string.format("STOP\t%s\t%.1f,%.1f\trail=%s\n", name, e.position.x - X, e.position.y - Y, tostring(e.connected_rail ~= nil)), true)
    else
      out("STOPFAIL\t" .. name .. "\t" .. tostring(e) .. "\n", true)
    end
  end
  -- train at A: front locomotive heading into A's dead end
  local d = 8
  local cars = {}
  for i, c in ipairs({{"locomotive", d}, {"fluid-wagon", d}, {"locomotive", (d + 8) % 16}}) do
    local ok, e = pcall(s.create_entity, {name = c[1], position = {A.cars[i].x, A.cars[i].y}, direction = c[2], force = force})
    if ok and e then cars[i] = e
    else out("CARFAIL\t" .. c[1] .. "\t" .. tostring(e) .. "\n", true) end
  end
  local train = cars[1] and cars[1].train
  if not train then out("TRAIN\tnone\n", true) return end
  out(string.format("TRAIN\tcarriages=%d\n", #train.carriages), true)
  cars[1].insert{name = "coal", count = 20}
  cars[3].insert{name = "coal", count = 20}
  pcall(function() cars[2].insert_fluid{name = "crude-oil", amount = 25000} end)
  -- power for the pumps and the inserter at B
  local bw = B.cars[2]
  local u, rt = B.u, B.right
  local pe = s.create_entity{name = "electric-energy-interface", position = {bw.x + rt[1] * 6 + u[1] * 6, bw.y + rt[2] * 6 + u[2] * 6}, force = force}
  pcall(function() pe.power_production = 10000000; pe.electric_buffer_size = 10000000 end)
  local pumps = {}
  for _, side in ipairs({1, -1}) do
    local pd = ({[0] = 0, [4] = 4, [8] = 8, [12] = 12})[0]
    -- pump direction: away from the wagon (unloading)
    local vx, vy = rt[1] * side, rt[2] * side
    local dir = (vx == 1 and 4) or (vx == -1 and 12) or (vy == 1 and 8) or 0
    for k = -4, 3 do
      local cx = bw.x + vx * 2 + u[1] * (k + 0.5)
      local cy = bw.y + vy * 2 + u[2] * (k + 0.5)
      local ok, p = pcall(s.create_entity, {name = "pump", position = {cx, cy}, direction = dir, force = force})
      if ok and p then
        pumps[#pumps + 1] = {p, side, k}
        out(string.format("PUMPAT\ts%d,k%d\t%.1f,%.1f\tdir=%d\n", side, k, p.position.x - X, p.position.y - Y, p.direction), true)
      else out(string.format("PUMPFAIL\tside=%d\tk=%d\t%s\n", side, k, tostring(p)), true) end
    end
    -- poles along that side, 4 tiles out
    for k = -6, 6, 6 do
      pcall(s.create_entity, {name = "medium-electric-pole", position = {bw.x + vx * 4 + u[1] * (k + 0.5), bw.y + vy * 4 + u[2] * (k + 0.5)}, force = force})
    end
  end
  pcall(s.create_entity, {name = "medium-electric-pole", position = {pe.position.x - rt[1] * 2, pe.position.y - rt[2] * 2}, force = force})
  -- refuelling: chest + inserter on the left of the front locomotive's spot at B
  local fl = B.cars[1]
  local lf = {-rt[1], -rt[2]}
  local idir = (lf[1] == 1 and 4) or (lf[1] == -1 and 12) or (lf[2] == 1 and 8) or 0   -- picks up from the left
  local ins = s.create_entity{name = "inserter", position = {fl.x + lf[1] * 1.5 + u[1] * 0.5, fl.y + lf[2] * 1.5 + u[2] * 0.5}, direction = idir, force = force}
  local ch = s.create_entity{name = "iron-chest", position = {fl.x + lf[1] * 2.5 + u[1] * 0.5, fl.y + lf[2] * 2.5 + u[2] * 0.5}, force = force}
  ch.insert{name = "coal", count = 50}
  pcall(s.create_entity, {name = "medium-electric-pole", position = {fl.x + lf[1] * 2.5 + u[1] * 2.5, fl.y + lf[2] * 2.5 + u[2] * 2.5}, force = force})
  out(string.format("FUEL\tinserter=%.1f,%.1f dir=%d\tchest=%.1f,%.1f\n", ins.position.x - X, ins.position.y - Y, ins.direction,
                    ch.position.x - X, ch.position.y - Y), true)
  local recs = {{station = "FDA2-A", wait_conditions = {{type = "time", ticks = 120, compare_type = "or"}}},
                {station = "FDA2-B", wait_conditions = {{type = "time", ticks = 900, compare_type = "or"}}}}
  train.schedule = {current = 2, records = recs}
  train.manual_mode = false
  storage.p2 = {train = train, pumps = pumps, wagon = cars[2], loco = cars, chest = ch, t0 = game.tick, X = X, Y = Y}
end

local function rail_probe2_tick()
  local p = storage.p2
  if not p or (game.tick - p.t0) % 300 ~= 0 or game.tick - p.t0 > 9000 then return end
  local t = p.train
  if not t.valid then out("TT\tinvalid\n", true) return end
  local wf = 0
  pcall(function() wf = p.wagon.get_fluid_contents()["crude-oil"] or 0 end)
  local pf = {}
  for _, q in ipairs(p.pumps) do
    local a = 0
    local okf, e = pcall(function() for _, v in pairs(q[1].get_fluid_contents()) do a = a + v end end)
    if not okf and not storage.pferr then storage.pferr = true; out("PFERR\t" .. tostring(e) .. "\n", true) end
    local st = "?"
    pcall(function() st = status_name(q[1].status) end)
    pf[#pf + 1] = string.format("s%d,k%d=%.0f/%s", q[2], q[3], a, st)
  end
  local fuel = {}
  for i, c in ipairs(p.loco) do
    if c.valid and c.type == "locomotive" then
      local inv = c.get_fuel_inventory()
      fuel[#fuel + 1] = i .. ":" .. (inv and inv.get_item_count("coal") or -1)
    end
  end
  local f = t.front_stock
  out(string.format("TT\t%d\tstate=%s\tstation=%s\tfront=%.1f,%.1f\twagon=%.0f\tpumps=%s\tfuel=%s\tchest=%d\n", game.tick - p.t0,
                    tostring(t.state), t.station and t.station.backer_name or "-", f.position.x - p.X, f.position.y - p.Y, wf,
                    table.concat(pf, " "), table.concat(fuel, " "), p.chest.get_item_count("coal")), true)
end

local function run()
  local s = game.surfaces.nauvis
  for _, e in pairs(s.find_entities_filtered{force = "enemy", area = {{-500, -500}, {500, 500}}}) do e.destroy() end
  out("MODE\t" .. MODE .. "\tproduct=" .. PRODUCT .. "\tresearch=" .. RESEARCH .. "\tpower=" .. POWER .. "\tseed=" .. s.map_gen_settings.seed .. "\tmod=" ..
      tostring(remote.call("factorio-design-ai", "version")) .. "\n", false)
  local force = game.forces.player
  if RESEARCH == "all" then
    force.research_all_technologies()
  else
    for _, t in ipairs(TECHS[RESEARCH]) do
      local ok = pcall(function() force.technologies[t].researched = true end)
      if not ok then out("NOTECH\t" .. t .. "\n", true) end
    end
  end
  local k = remote.call("factorio-design-ai", "kit", "player", POWER)
  out(string.format("KIT\ttier=%s\tfurnace=%s\tins=%s\tpole=%s\tpower=%s\tcoal_feed=%s\tug=%s\tmissing=%s\n", k.kit.tier,
                    k.kit.furnace, k.kit.ins, k.kit.pole, k.kit.power, tostring(k.kit.coal_feed), tostring(k.kit.ug),
                    table.concat(k.missing, ",")), true)
  local prof = helpers.create_profiler()
  -- oil is rarely near the start: make sure the map out to the nearest oil well exists (the planner
  -- pipes the crude oil to a factory at the start).
  local center, radius = {x = 0, y = 0}, 128
  local oil_dist = 0
  if PRODUCT == "plastic-bar" or PRODUCT == "chemical-science-pack" or PRODUCT == "production-science-pack" or PRODUCT == "utility-science-pack" or PRODUCT == "oil2-test" then
    for _, r in ipairs({256, 512, 800}) do
      s.request_to_generate_chunks({0, 0}, math.ceil(r / 32))
      s.force_generate_chunk_requests()
      local best
      for _, w in pairs(s.find_entities_filtered{name = "crude-oil", area = {{-r, -r}, {r, r}}}) do
        local d = w.position.x ^ 2 + w.position.y ^ 2
        if not best or d < best[1] then best = {d, w.position} end
      end
      if best then
        -- the factory stays at the start (ores); the planner pipes the crude oil in from the well
        oil_dist = math.floor(math.sqrt(best[1]))
        out(string.format("OIL\tnearest well at (%d,%d), %d tiles\n", best[2].x, best[2].y, oil_dist), true)
        -- a player who found one well has seen the land around it: other wells of the field too
        local r2 = oil_dist + 150
        if r2 > r then
          s.request_to_generate_chunks({0, 0}, math.ceil(r2 / 32))
          s.force_generate_chunk_requests()
        end
        break
      end
    end
  end
  if PRODUCT == "chemical-science-pack" or PRODUCT == "plastic-bar" or PRODUCT == "production-science-pack" or PRODUCT == "utility-science-pack" or PRODUCT == "oil2-test" then
    -- record the map for offline planner tests (same format as fda-sim's fda-scan.txt)
    local r = math.max(radius + 100, oil_dist + 150)
    s.request_to_generate_chunks({center.x, center.y}, math.ceil(r / 32) + 1)
    s.force_generate_chunk_requests()
    local area = {{center.x - r, center.y - r}, {center.x + r, center.y + r}}
    local lines = {string.format("S\t%d\t%d\t%d\t%d", s.map_gen_settings.seed, r, center.x, center.y)}
    for _, e in pairs(s.find_entities_filtered{area = area, type = "resource"}) do
      lines[#lines + 1] = string.format("R\t%s\t%.1f\t%.1f\t%d", e.name, e.position.x, e.position.y, e.amount)
    end
    for _, t in pairs(s.find_tiles_filtered{area = area, name = {"water", "deepwater", "water-green", "deepwater-green",
                                                                    "water-shallow", "water-mud"}}) do
      lines[#lines + 1] = string.format("W\t%d\t%d", t.position.x, t.position.y)
    end
    for _, c in pairs(s.find_entities_filtered{area = area, type = "cliff"}) do
      local b = c.bounding_box
      lines[#lines + 1] = string.format("C\t%.1f\t%.1f\t%.1f\t%.1f", b.left_top.x, b.left_top.y, b.right_bottom.x, b.right_bottom.y)
    end
    for _, e in pairs(s.find_entities_filtered{area = area, force = "enemy"}) do
      local b = e.bounding_box
      lines[#lines + 1] = string.format("E\t%.1f\t%.1f\t%.1f\t%.1f", b.left_top.x, b.left_top.y, b.right_bottom.x, b.right_bottom.y)
    end
    helpers.write_file("fda-scan.txt", table.concat(lines, "\n") .. "\n")
  end
  prof.reset()
  local plan = remote.call("factorio-design-ai", "plan", s.index, center, radius,
                           {power = POWER, robots = MODE == "robots"}, PRODUCT)
  prof.stop()
  out({"", "PLANTIME\t", prof, "\n"}, true)
  if plan.timing then
    out({"", "TIME\tgen ", plan.timing.gen, "\tscan ", plan.timing.scan, "\tplan ", plan.timing.plan, "\n"}, true)
    for _, st in ipairs(plan.timing.steps or {}) do out({"", "STEP\t", st, "\n"}, true) end
  end
  if plan.error then
    out("PLANFAIL\t" .. plan.error .. "\n", true)
    storage.done = true
    return
  end
  local lines = {string.format("PLAN\tentities=%d\twires=%d\trate=%s", #plan.entities, #plan.wires, tostring(plan.rate_per_min))}
  for _, n in ipairs(plan.notes) do lines[#lines + 1] = "NOTE\t" .. n end
  out(table.concat(lines, "\n") .. "\n", true)
  -- robot mode: the hub's chests get the materials for free here (a player brings them in play)
  local r = remote.call("factorio-design-ai", "apply", plan, "player", MODE, {free = true, robots = ROBOTS})
  if r.missing and #r.missing > 0 then
    for _, m in ipairs(r.missing) do out("MISSING\t" .. m[1] .. "\t" .. m[2] .. "\n", true) end
  end
  if MODE == "robots" then out(string.format("ROBOTS\tstage1=%s\tstage2=%s\n", tostring(r.stage1), tostring(r.staged)), true) end
  out(string.format("APPLY\tplaced=%d\tfailed=%d\twires=%d\twires_failed=%d\tcleared=%d\n",
                    r.placed, r.failed, r.wires, r.wires_failed, r.cleared), true)
  for _, e in ipairs(r.errors) do out("ERR\t" .. e .. "\n", true) end
  local area = {{plan.area[1][1] - 1, plan.area[1][2] - 1}, {plan.area[2][1] + 1, plan.area[2][2] + 1}}
  if MODE == "ghost" then
    local ghosts = s.count_entities_filtered{area = area, name = "entity-ghost"}
    local recipe_on_ghost = 0
    for _, g in pairs(s.find_entities_filtered{area = area, name = "entity-ghost", ghost_type = "assembling-machine"}) do
      local ok, rc = pcall(function() return g.get_recipe() end)
      if ok and rc then recipe_on_ghost = recipe_on_ghost + 1 end
    end
    local marked = 0
    for _, t in pairs(s.find_entities_filtered{area = area, to_be_deconstructed = true}) do
      if t.type == "tree" or t.type == "simple-entity" then t.destroy(); marked = marked + 1 end
    end
    local n = remote.call("factorio-design-ai", "revive_ghosts", s.index, "player", area)
    -- what the player is told to do after placing steam power as ghosts
    for _, e in pairs(s.find_entities_filtered{area = area, name = {"boiler", "burner-inserter"}}) do
      e.insert{name = "coal", count = e.name == "boiler" and 20 or 5}
    end
    out(string.format("GHOST\tghosts=%d\tassembler_ghosts_with_recipe=%d\tdecon_marked_removed=%d\trevived=%d\tleft=%d\n",
                      ghosts, recipe_on_ghost, marked, n, s.count_entities_filtered{area = area, name = "entity-ghost"}), true)
  end
  local ents, recipes = {}, 0
  for _, e in pairs(s.find_entities_filtered{area = area, force = "player"}) do
    if e.type ~= "entity-ghost" and e.type ~= "character" then
      ents[#ents + 1] = e
      if e.type == "assembling-machine" and e.get_recipe() then recipes = recipes + 1 end
    end
  end
  local nets = {}
  for _, e in pairs(ents) do
    if e.type == "electric-pole" and e.electric_network_id then nets[e.electric_network_id] = true end
  end
  local nn = 0
  for _ in pairs(nets) do nn = nn + 1 end
  out(string.format("BUILT\tentities=%d\tassemblers_with_recipe=%d\telectric_networks=%d\ttick=%d\n",
                    #ents, recipes, nn, game.tick), true)
  storage.ents, storage.t0, storage.done = ents, game.tick, true
  storage.area = area
  storage.block_at = plan.block_at
  storage.probes = plan.probes
  pcall(function()
  -- diagnostics: underground pairing as built (API name differs between versions: try several)
  local ug, unpaired = 0, {}
  for _, e in pairs(ents) do
    if e.valid and e.type == "underground-belt" then
      ug = ug + 1
      local nb
      for _, key in ipairs({"neighbours", "underground_neighbour", "underground_belt_neighbour"}) do
        local ok, v = pcall(function() return e[key] end)
        if ok then nb = v or false break end
      end
      if nb == false then unpaired[#unpaired + 1] = string.format("%s@%.1f,%.1f d%d", e.belt_to_ground_type, e.position.x, e.position.y, e.direction) end
      if nb == nil then unpaired[#unpaired + 1] = "unknown-api" break end
    end
  end
  out(string.format("UG\tcount=%d\tunpaired=%d\t%s\n", ug, #unpaired, table.concat(unpaired, " ")), true)
  end)
end

local function stats()
  local s = game.surfaces.nauvis
  if MODE == "robots" and storage.area then
    -- robots keep building: count what stands now, and how far construction is
    local ents = {}
    for _, e in pairs(s.find_entities_filtered{area = storage.area, force = "player"}) do
      if e.type ~= "entity-ghost" and e.type ~= "character" and e.type ~= "construction-robot" then ents[#ents + 1] = e end
    end
    storage.ents = ents
    local ghosts = s.count_entities_filtered{area = storage.area, name = "entity-ghost"}
    local decon = s.count_entities_filtered{area = storage.area, to_be_deconstructed = true}
    local bots, idle, nets, charge = 0, 0, 0, 0
    pcall(function()
      for _, n in pairs(game.forces.player.logistic_networks[s.name] or {}) do
        nets = nets + 1
        bots = bots + n.all_construction_robots
        idle = idle + n.available_construction_robots
      end
    end)
    local coal = -1
    pcall(function()
      for _, n in pairs(game.forces.player.logistic_networks[s.name] or {}) do coal = math.max(coal, n.get_item_count("coal")) end
    end)
    local rp = 0
    for _, e in pairs(s.find_entities_filtered{area = storage.area, name = "roboport", force = "player"}) do
      rp = rp + 1
      if e.energy > 0 then charge = charge + 1 end
    end
    if not storage.built_tick and ghosts == 0 then storage.built_tick = game.tick - storage.t0 end
    local okev, ev = pcall(remote.call, "factorio-design-ai", "robot_events")
    if okev then
      for k = (storage.ev_seen or 0) + 1, #ev do
        if ev[k].msg then out(string.format("EVT\t%d\t%s\n", ev[k].tick - storage.t0, ev[k].msg), true)
        else
        out(string.format("STAGE\t%d\tstage=%s\tplaced=%s\topen=%s\n", ev[k].tick - storage.t0, tostring(ev[k].stage),
                          tostring(ev[k].placed), tostring(ev[k].open)), true)
        end
      end
      storage.ev_seen = #ev
    end
    if ghosts > 0 and ghosts < 300 and (game.tick - storage.t0) % 14400 == 0 then
      -- what the robots do not build, and whether the network holds the item
      local by, where = {}, {}
      local net
      local g1 = s.find_entities_filtered{area = storage.area, name = "entity-ghost", limit = 1}[1]
      pcall(function() net = g1 and s.find_logistic_network_by_position(g1.position, "player") end)
      for _, g in pairs(s.find_entities_filtered{area = storage.area, name = "entity-ghost"}) do
        by[g.ghost_name] = (by[g.ghost_name] or 0) + 1
        if #where < 8 then
          local cov = 0
          pcall(function() cov = #s.find_entities_filtered{position = g.position, radius = 55, name = "roboport"} end)
          local hit = {}
          pcall(function()
            for _, o in pairs(s.find_entities_filtered{area = g.bounding_box}) do
              if o ~= g and o.type ~= "resource" then hit[#hit + 1] = o.name end
            end
            hit[#hit + 1] = "tile:" .. s.get_tile(g.position.x, g.position.y).name
          end)
          where[#where + 1] = string.format("%s@%.1f,%.1f(rp%d;%s)", g.ghost_name, g.position.x, g.position.y, cov, table.concat(hit, ","))
        end
      end
      local parts = {}
      for k, v in pairs(by) do
        local have = "?"
        pcall(function()
          local it = prototypes.entity[k].items_to_place_this[1]
          have = tostring(net and net.get_item_count(it.name or it) or "nonet")
        end)
        parts[#parts + 1] = k .. "=" .. v .. "(net " .. have .. ")"
      end
      out("GHOSTS\t" .. table.concat(parts, " ") .. "\t" .. table.concat(where, " ") .. "\n", true)
    end
    out(string.format("BOTS\t%d\tghosts=%d\tdecon=%d\tbuilt=%d\troboports=%d\tpowered=%d\tnetworks=%d\trobots=%d\tidle=%d\tdone_at=%s\tcoal=%d\n",
                      game.tick - storage.t0, ghosts, decon, #ents, rp, charge, nets, bots, idle,
                      tostring(storage.built_tick), coal), true)
  end
  local st = game.forces.player.get_item_production_statistics(s)
  local parts = {string.format("T\t%d\tdaytime=%.3f", game.tick - storage.t0, s.daytime)}
  for _, it in ipairs(ITEMS) do
    parts[#parts + 1] = string.format("%s=%d/%d", it, st.get_input_count(it), st.get_output_count(it))
  end
  local okf, fst = pcall(function() return game.forces.player.get_fluid_production_statistics(s) end)
  for _, fl in ipairs(okf and {"crude-oil", "heavy-oil", "light-oil", "petroleum-gas", "lubricant", "sulfuric-acid"} or {}) do
    parts[#parts + 1] = string.format("%s=%d/%d", fl, fst.get_input_count(fl), fst.get_output_count(fl))
  end
  local counts = {}
  for _, e in pairs(storage.ents) do
    if e.valid and e.status then
      local k = e.name .. ":" .. status_name(e.status)
      if e.type == "assembling-machine" then
        local ok, rc = pcall(function() return e.get_recipe() end)
        if ok and rc then
          k = "AM[" .. rc.name .. "]:" .. status_name(e.status)
          if e.status == defines.entity_status.item_ingredient_shortage then
            -- which ingredient is missing
            local okI, inv = pcall(function()
              return e.get_inventory(defines.inventory.crafter_input or defines.inventory.assembling_machine_input)
            end)
            if not okI then inv = nil end
            for _, ing in pairs(inv and rc.ingredients or {}) do
              if ing.type == "item" and inv and inv.get_item_count(ing.name) < ing.amount then
                local mk = "MISS[" .. rc.name .. "]:" .. ing.name
                counts[mk] = (counts[mk] or 0) + 1
              end
            end
          end
        end
      end
      counts[k] = (counts[k] or 0) + 1
    end
  end
  local cs = {}
  for k, v in pairs(counts) do cs[#cs + 1] = k .. "=" .. v end
  table.sort(cs)
  out(table.concat(parts, "\t") .. "\nSTATUS\t" .. table.concat(cs, "\t") .. "\n", true)
  if (game.tick - storage.t0) % 7200 == 0 and storage.probes then pcall(function()
    -- belt contents at the bus probes (lane before each tap, tap branch, block port, lane head/end)
    local pl = {"PROBE\t" .. (game.tick - storage.t0)}
    for _, pr in ipairs(storage.probes) do
      local e = s.find_entities_filtered{position = {pr[2] + 0.5, pr[3] + 0.5}, radius = 0.3,
                                          type = {"transport-belt", "underground-belt", "splitter"}}[1]
      local t = {}
      if e then
        for i = 1, e.get_max_transport_line_index() do
          for _, it in pairs(e.get_transport_line(i).get_contents()) do
            t[#t + 1] = it.name .. "x" .. it.count .. "@" .. i
          end
        end
      else t[1] = "nobelt" end
      pl[#pl + 1] = pr[1] .. "=" .. table.concat(t, ",")
    end
    out(table.concat(pl, "\t") .. "\n", true)
  end) end
  if (game.tick - storage.t0) % 36000 == 0 then pcall(function()
    -- where coal and ore sit: furnaces without fuel, and the contents of belts next to them
    local lines = {}
    for _, e in pairs(storage.ents) do
      if e.valid and e.type == "furnace" and e.status == defines.entity_status.no_fuel then
        local b = s.find_entities_filtered{position = {e.position.x - 2, e.position.y - 0.5}, radius = 0.6, type = "transport-belt"}[1]
        local lane = ""
        if b then
          for i = 1, 2 do
            local c = b.get_transport_line(i).get_contents()
            local t = {}
            for _, it in pairs(c) do t[#t + 1] = (it.name or "?") .. "x" .. (it.count or 0) end
            lane = lane .. " L" .. i .. "[" .. table.concat(t, ",") .. "]"
          end
        end
        lines[#lines + 1] = string.format("%.1f,%.1f%s", e.position.x, e.position.y, lane)
      end
    end
    if #lines > 0 then out("NOFUEL\t" .. table.concat(lines, " | ") .. "\n", true) end
    -- items held on every underground belt (an unpaired entrance fills up, its exit stays empty)
    local ul = {}
    for _, e in pairs(storage.ents) do
      if e.valid and e.type == "underground-belt" then
        local n = 0
        for i = 1, 4 do
          local ok, tl = pcall(function() return e.get_transport_line(i) end)
          if ok and tl then n = n + #tl end
        end
        ul[#ul + 1] = string.format("%s@%.1f,%.1f:%d", e.belt_to_ground_type:sub(1, 1), e.position.x, e.position.y, n)
      end
    end
    out("UGITEMS\t" .. table.concat(ul, " ") .. "\n", true)
    -- what ended up in chests, and which lane carries what on belts next to assemblers' inserters
    local chest = {}
    for _, e in pairs(storage.ents) do
      if e.valid and e.type == "container" then
        for _, it in pairs(e.get_inventory(defines.inventory.chest).get_contents()) do
          chest[it.name] = (chest[it.name] or 0) + it.count
        end
      end
    end
    local cs2 = {}
    for k, v in pairs(chest) do cs2[#cs2 + 1] = k .. "=" .. v end
    table.sort(cs2)
    out("CHESTS\t" .. table.concat(cs2, "\t") .. "\n", true)
    local lanes = {}
    for _, e in pairs(storage.ents) do
      local b = storage.block_at
      if e.valid and e.type == "transport-belt" and b and math.abs(e.position.x - b[1] - 7) < 9 and math.abs(e.position.y - b[2] - 5) < 7 then
        for i = 1, 2 do
          for _, it in pairs(e.get_transport_line(i).get_contents()) do
            local k = it.name .. "@L" .. i
            lanes[k] = (lanes[k] or 0) + it.count
          end
        end
      end
    end
    local ls = {}
    for k, v in pairs(lanes) do ls[#ls + 1] = k .. "=" .. v end
    table.sort(ls)
    out("LANES(main block belts)\t" .. table.concat(ls, "\t") .. "\n", true)
  end) end
end

script.on_event(defines.events.on_tick, function()
  if game.tick < 2 then return end
  if MODE == "railprobe2" then
    if not storage.done then
      storage.done = true
      local ok, err = pcall(rail_probe2)
      if not ok then out("LUAERR\t" .. tostring(err) .. "\n", true) end
    else
      local ok, err = pcall(rail_probe2_tick)
      if not ok and not storage.p2err then storage.p2err = true; out("LUAERR\t" .. tostring(err) .. "\n", true) end
    end
    return
  end
  if MODE == "railprobe" then
    if not storage.done then
      storage.done = true
      local ok, err = pcall(rail_probe)
      if not ok then out("LUAERR\t" .. tostring(err) .. "\n", true) end
    elseif storage.probe_train and (game.tick - storage.probe_t0) % 300 == 0 and game.tick - storage.probe_t0 <= 7200 then
      local t = storage.probe_train
      if t.valid then
        local f = t.front_stock
        out(string.format("TT\t%d\tstate=%s\tspeed=%.3f\tfront=%.1f,%.1f\tstation=%s\n", game.tick - storage.probe_t0,
                          tostring(t.state), t.speed, f.position.x - storage.probe_rx, f.position.y - storage.probe_ry,
                          t.station and t.station.backer_name or "-"), true)
      else
        out("TT\tinvalid\n", true)
      end
    end
    return
  end
  if not storage.done then
    local ok, err = pcall(run)
    if not ok then out("LUAERR\t" .. tostring(err) .. "\n", true); storage.done = true; storage.ents = {} end
    return
  end
  if storage.t0 then
    local dt = game.tick - storage.t0
    if dt > 0 and dt % STAT_EVERY == 0 then stats() end
  end
end)
