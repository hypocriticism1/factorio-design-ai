-- Places a plan on a surface, either as ghosts (normal play: robots or the player build them)
-- or instantly (cheat/editor/testing). Positions in a plan are absolute map positions.
local M = {}

local function clear_area(surface, force, e, instant, player)
  local hw, hh = e.w / 2, e.h / 2
  local area = {{e.x - hw + 0.05, e.y - hh + 0.05}, {e.x + hw - 0.05, e.y + hh - 0.05}}
  if e.clear then area = {{e.clear[1] + 0.05, e.clear[2] + 0.05}, {e.clear[3] - 0.05, e.clear[4] - 0.05}} end
  if e.train then return 0 end
  local n = 0
  for _, o in pairs(surface.find_entities_filtered{area = area, type = {"tree", "simple-entity", "item-entity", "cliff"}}) do
    if instant then
      o.destroy()
    elseif o.type ~= "item-entity" and not o.to_be_deconstructed() then
      o.order_deconstruction(force, player)
    end
    n = n + 1
  end
  return n
end

local function set_recipe(ent, recipe)
  if not recipe then return true end
  return pcall(function() ent.set_recipe(recipe) end)
end

local function connector(ent)
  local ok, c = pcall(function() return ent.get_wire_connector(defines.wire_connector_id.pole_copper, true) end)
  if ok then return c end
end

-- one entity, real (instant) or as a ghost; returns the entity or nil, error
local FUEL = {boiler = 50, ["burner-inserter"] = 5, locomotive = 50}   -- coal robots deliver into ghosts (robot mode)
M.FUEL = FUEL

local function place_one(surface, force, e, instant, player, fuel)
  local params = {position = {e.x, e.y}, direction = e.dir or 0, force = force, raise_built = true}
  if instant then
    params.name = e.name
    params.create_build_effect_smoke = false
  else
    params.name = "entity-ghost"
    params.inner_name = e.name
    params.player = player
  end
  if e.recipe then
    if instant then params.recipe = e.recipe else params.tags = {fda_recipe = e.recipe} end
  end
  if e.ug then params.type = e.ug end            -- underground belt: "input" or "output"
  if e.prio and not instant then
    params.tags = params.tags or {}
    params.tags.fda_prio = e.prio
  end
  if not instant and (e.stop_name or e.train) then
    params.tags = params.tags or {}
    params.tags.fda_stop = e.stop_name
    if e.train then params.tags.fda_sched = e.train.sched end
  end
  local ok, ent = pcall(surface.create_entity, params)
  if not (ok and ent) then return nil, tostring(ent) end
  if e.prio and instant then pcall(function() ent.splitter_output_priority = e.prio end) end
  if e.stop_name and instant then pcall(function() ent.backer_name = e.stop_name end) end
  if e.recipe then
    local cur
    pcall(function() local rc = ent.get_recipe(); cur = rc and rc.name end)
    if cur ~= e.recipe then set_recipe(ent, e.recipe) end
  end
  if fuel and FUEL[e.name] and not instant then
    -- robots bring the first coal (Factorio 2: a ghost's insert plan)
    pcall(function()
      ent.insert_plan = {{id = {name = "coal"},
                          items = {in_inventory = {{inventory = defines.inventory.fuel, stack = 0, count = FUEL[e.name]}}}}}
    end)
  end
  return ent
end

local function wire(a, b, r)
  local ca, cb = a and a.valid and connector(a), b and b.valid and connector(b)
  if ca and cb then
    local ok = pcall(function() ca.connect_to(cb, false) end)
    if ok then r.wires = r.wires + 1 else r.wires_failed = r.wires_failed + 1 end
  else
    r.wires_failed = r.wires_failed + 1
  end
end

-- a train's schedule (records {station, wait = {conditions}}), automatic once it has all its cars
local function start_train(ent, sched, ncars)
  local t = ent.train
  if not t or #t.carriages < (ncars or 1) then return false end
  local recs = {}
  for _, r in ipairs(sched) do recs[#recs + 1] = {station = r.station, wait_conditions = r.wait} end
  local ok = pcall(function()
    t.schedule = {current = 1, records = recs}
    t.manual_mode = false
  end)
  return ok
end
M.start_train = start_train

-- plan = {entities = {{name, x, y, w, h, dir, recipe}}, wires = {{i, j}}}
-- opts = {mode = "ghost"|"instant"|"robots", player = LuaPlayer|nil}
function M.apply(surface, force, plan, opts)
  opts = opts or {}
  if opts.mode == "robots" then return M.apply_robots(surface, force, plan, opts) end
  local instant = opts.mode == "instant"
  local player = opts.player
  local r = {placed = 0, failed = 0, cleared = 0, recipes_failed = 0, wires = 0, wires_failed = 0, errors = {}}
  local made = {}
  for i, e in ipairs(plan.entities) do
    r.cleared = r.cleared + clear_area(surface, force, e, instant, player)
    local ent, err = place_one(surface, force, e, instant, player)
    if ent then
      made[i] = ent
      r.placed = r.placed + 1
      -- instant build is a cheat anyway: give steam power its starting coal (ghost mode asks the player)
      if instant and (e.name == "boiler" or e.name == "burner-inserter") then
        pcall(function() ent.insert{name = "coal", count = e.name == "boiler" and 20 or 5} end)
      end
    else
      r.failed = r.failed + 1
      if #r.errors < 10 then r.errors[#r.errors + 1] = e.name .. " @ " .. e.x .. "," .. e.y .. ": " .. tostring(err) end
    end
  end
  for _, w in ipairs(plan.wires or {}) do wire(made[w[1]], made[w[2]], r) end
  if instant then
    for i, e in ipairs(plan.entities) do
      local ent = made[i]
      if ent and e.train then
        if ent.type == "locomotive" then pcall(function() ent.insert{name = "coal", count = 50} end) end
        start_train(ent, e.train.sched, e.train.cars)
      end
      if ent and e.fuel_chest then pcall(function() ent.insert{name = "coal", count = 200} end) end
    end
  end
  return r
end

---------------------------------------------------------------------------- robot mode
-- The plan carries a roboport network (stage 1 with the power plant and all poles) and a hub: a
-- roboport, storage chests and (with solar researched) a few panels. Applying builds the hub from
-- the player's inventory, puts the construction robots into the hub roboport and every other item
-- into the storage chests, and places the stage-1 ghosts. When those are built (or after 20
-- minutes) the rest of the factory follows as ghosts. Nothing is built for free unless the caller
-- passes opts.free (test harness).

local function item_of(name)
  local pr = prototypes.entity[name]
  local its = pr and pr.items_to_place_this
  local it = its and its[1]
  if not it then return nil end
  if type(it) == "string" then return it, 1 end
  return it.name, it.count or 1
end

-- items the plan needs: {item = count}
function M.bill(plan, robots)
  local need = {}
  for _, e in ipairs(plan.entities) do
    local it, c = item_of(e.name)
    if it then need[it] = (need[it] or 0) + c end
    if FUEL[e.name] then need.coal = (need.coal or 0) + FUEL[e.name] end
  end
  -- a few spare (a robot may lose an item, a building may be replaced)
  for it, c in pairs(need) do need[it] = c + math.ceil(c * 0.02) end
  if robots and robots > 0 then need["construction-robot"] = (need["construction-robot"] or 0) + robots end
  return need
end

local function stage_of(e)
  if e.hub then return 0 end
  if e.train then return 4 end            -- rolling stock last, on finished track
  return e.stage or 3
end

function M.apply_robots(surface, force, plan, opts)
  local player = opts.player
  local r = {placed = 0, failed = 0, cleared = 0, recipes_failed = 0, wires = 0, wires_failed = 0, errors = {},
             missing = {}, staged = 0}
  local robots = opts.robots or 200
  local inv = (not opts.free) and player and player.get_main_inventory()
  local need = M.bill(plan, robots)
  -- cliffs in the way: robots blow them up with cliff explosives
  local cliffs = {}
  for _, e in ipairs(plan.entities) do
    local hw, hh = e.w / 2, e.h / 2
    for _, c in pairs(surface.find_entities_filtered{area = {{e.x - hw + 0.05, e.y - hh + 0.05}, {e.x + hw - 0.05, e.y + hh - 0.05}},
                                                      type = "cliff"}) do
      cliffs[c.unit_number or (c.position.x .. "," .. c.position.y)] = true
    end
  end
  local ncl = 0
  for _ in pairs(cliffs) do ncl = ncl + 1 end
  if ncl > 0 then need["cliff-explosives"] = (need["cliff-explosives"] or 0) + ncl end
  r.cliffs = ncl
  -- steam power: a coal reserve in the hub; robots keep the boilers topped up from it until the
  -- coal belts run (a boiler at full load burns a stack of coal in about two minutes)
  local boilers = 0
  for _, e in ipairs(plan.entities) do if e.name == "boiler" then boilers = boilers + 1 end end
  local trains = 0
  for _, e in ipairs(plan.entities) do if e.fuel_chest then trains = trains + 1 end end
  if boilers > 0 or trains > 0 then
    r.coal_reserve = opts.coal_reserve or (200 * boilers + 1000 * trains)
    need.coal = (need.coal or 0) + r.coal_reserve
  end
  if not opts.free then
    if not inv then r.errors[1] = "robot mode needs a player with an inventory"; r.failed = #plan.entities; return r end
    for it, c in pairs(need) do
      local have = inv.get_item_count(it)
      if have < c then r.missing[#r.missing + 1] = {it, c - have} end
    end
    if #r.missing > 0 then
      table.sort(r.missing, function(a, b) return a[1] < b[1] end)
      r.failed = #plan.entities
      r.errors[1] = "missing items"
      return r
    end
  end
  local function take(it, c)
    if inv and c > 0 then inv.remove{name = it, count = c} end
  end
  -- 1. the hub, built at once from the player's items
  local made, hubport, chests = {}, nil, {}
  for i, e in ipairs(plan.entities) do
    if stage_of(e) == 0 then
      r.cleared = r.cleared + clear_area(surface, force, e, true, player)
      local ent, err = place_one(surface, force, e, true, player)
      if ent then
        made[i] = ent
        r.placed = r.placed + 1
        local it, c = item_of(e.name)
        if it then take(it, c); need[it] = need[it] - c end
        if e.name == "roboport" then hubport = ent end
        if ent.type == "logistic-container" then chests[#chests + 1] = ent end
      else
        r.failed = r.failed + 1
        r.errors[#r.errors + 1] = "hub " .. e.name .. ": " .. tostring(err)
      end
    end
  end
  if not hubport or #chests == 0 then
    r.errors[#r.errors + 1] = "the hub could not be built"
    return r
  end
  -- 2. robots into the roboport, everything else into the storage chests
  local nrob = need["construction-robot"] or 0
  if nrob > 0 then
    local n = hubport.insert{name = "construction-robot", count = nrob}
    take("construction-robot", n)
    need["construction-robot"] = nrob - n
  end
  local left = 0
  for it, c in pairs(need) do
    if c > 0 then
      for _, ch in ipairs(chests) do
        if c <= 0 then break end
        local n = ch.insert{name = it, count = c}
        take(it, n)
        c = c - n
      end
      left = left + math.max(0, c)
    end
  end
  if left > 0 then r.errors[#r.errors + 1] = left .. " items did not fit into the hub chests (they stay with you)" end
  -- 3. stage 1 as ghosts; stages 2 and 3 wait for the one before
  local ghosts, later = {}, {{}, {}, {}}
  for i, e in ipairs(plan.entities) do
    local st = stage_of(e)
    if st == 1 then
      r.cleared = r.cleared + clear_area(surface, force, e, false, player)
      local ent, err = place_one(surface, force, e, false, player, true)
      if ent then made[i] = ent; ghosts[#ghosts + 1] = ent; r.placed = r.placed + 1
      else
        r.failed = r.failed + 1
        if #r.errors < 10 then r.errors[#r.errors + 1] = e.name .. " @ " .. e.x .. "," .. e.y .. ": " .. tostring(err) end
      end
    elseif st >= 2 then
      table.insert(later[st - 1], i)
    end
  end
  -- within a stage: roboports and poles first
  for _, l in ipairs(later) do
    local keyed = {}
    for k, i in ipairs(l) do
      local n = plan.entities[i].name
      keyed[k] = {(n == "roboport" or n:find("electric%-pole") or n == "substation") and 0 or 1, k, i}
    end
    table.sort(keyed, function(a, b) if a[1] ~= b[1] then return a[1] < b[1] end return a[2] < b[2] end)
    for k, v in ipairs(keyed) do l[k] = v[3] end
  end
  for _, w in ipairs(plan.wires or {}) do
    if made[w[1]] and made[w[2]] then wire(made[w[1]], made[w[2]], r) end
  end
  storage.fda_jobs = storage.fda_jobs or {}
  local fchests = {}
  for _, e in ipairs(plan.entities) do if e.fuel_chest then fchests[#fchests + 1] = {e.x, e.y} end end
  if boilers > 0 or #fchests > 0 then
    storage.fda_feed = storage.fda_feed or {}
    table.insert(storage.fda_feed, {surface = surface.index, force = force.name, area = plan.area, t0 = game.tick,
                                    chests = fchests})
  end
  table.insert(storage.fda_jobs, {surface = surface.index, force = force.name, plan = plan, later = later,
                                  ghosts = ghosts, t0 = game.tick, player = player and player.index, stage = 1,
                                  area = plan.area})
  r.staged = #later[1] + #later[2] + #later[3]
  r.stage1 = #ghosts
  return r
end

-- the entity of plan entry e as built (real or still a ghost)
local function find_built(surface, e)
  local f = surface.find_entities_filtered{position = {e.x, e.y}, radius = 0.3, name = e.name}[1]
  return f or surface.find_entities_filtered{position = {e.x, e.y}, radius = 0.3, ghost_name = e.name}[1]
end

-- robots top up boilers (and burner inserters) from the logistic network while their fuel runs low;
-- once the coal belts keep them full no request is made. Stops after five hours.
local function note(msg)
  storage.fda_events = storage.fda_events or {}
  table.insert(storage.fda_events, {tick = game.tick, msg = msg})
end
local LOW = {boiler = 20, ["burner-inserter"] = 2}
local FULL = {boiler = 50, ["burner-inserter"] = 5}
function M.tick_feed()
  local feeds = storage.fda_feed
  if not feeds or #feeds == 0 then return end
  for fi = #feeds, 1, -1 do
    local f = feeds[fi]
    local surface, force = game.surfaces[f.surface], game.forces[f.force]
    if not (surface and force) or game.tick - f.t0 > 5 * 216000 then
      table.remove(feeds, fi)
    else
      for _, c in ipairs(f.chests or {}) do
        local ch = surface.find_entities_filtered{position = c, radius = 0.5, name = "iron-chest", force = force}[1]
        if not ch and not f.warned then
          f.warned = true
          note("fuel chest not found at " .. c[1] .. "," .. c[2])
        end
        if ch and ch.get_item_count("coal") < 30 then
          local busy = false
          pcall(function() busy = ch.item_request_proxy ~= nil end)
          if not busy then
            local ok, err = pcall(function()
              surface.create_entity{name = "item-request-proxy", position = ch.position, force = force, target = ch,
                                    modules = {{id = {name = "coal"},
                                                items = {in_inventory = {{inventory = defines.inventory.chest, stack = 0, count = 50}}}}}}
            end)
            if not ok and not f.cherr then f.cherr = true; note("fuel chest request: " .. tostring(err)) end
          end
        end
      end
      -- locomotives waiting at a stop with little fuel: robots bring it straight to them
      for _, l in pairs(surface.find_entities_filtered{area = f.area, name = "locomotive", force = force}) do
        local inv = l.get_fuel_inventory()
        local tr = l.train
        if inv and inv.get_item_count("coal") < 10 and tr and tr.speed == 0 then
          local busy = false
          pcall(function() busy = l.item_request_proxy ~= nil end)
          if not busy then
            local ok, err = pcall(function()
              surface.create_entity{name = "item-request-proxy", position = l.position, force = force, target = l,
                                    modules = {{id = {name = "coal"},
                                                items = {in_inventory = {{inventory = defines.inventory.fuel, stack = 0, count = 50}}}}}}
            end)
            if not ok and not f.loerr then f.loerr = true; note("locomotive fuel request: " .. tostring(err)) end
          end
        end
      end
      for _, b in pairs(surface.find_entities_filtered{area = f.area, name = {"boiler", "burner-inserter"}, force = force}) do
        local inv = b.get_fuel_inventory()
        local have = inv and inv.get_item_count("coal") or 0
        if have < LOW[b.name] then
          local busy = false
          pcall(function() busy = b.item_request_proxy ~= nil end)
          if not busy then
            pcall(function()
              surface.create_entity{name = "item-request-proxy", position = b.position, force = force, target = b,
                                    modules = {{id = {name = "coal"},
                                                items = {in_inventory = {{inventory = defines.inventory.fuel, stack = 0,
                                                                          count = FULL[b.name] - have}}}}}}
            end)
            f.requests = (f.requests or 0) + 1
          end
        end
      end
    end
  end
end

-- call every couple of seconds: place the next stage of robot jobs whose current stage is built
function M.tick_jobs()
  local jobs = storage.fda_jobs
  if not jobs or #jobs == 0 then return end
  for ji = #jobs, 1, -1 do
    local job = jobs[ji]
    local surface, force = game.surfaces[job.surface], game.forces[job.force]
    local open = 0
    for _, g in ipairs(job.ghosts) do if g.valid then open = open + 1 end end
    -- the power plant also needs its first coal (item requests) before the next stage draws power
    local pending = 0
    if job.stage == 1 and job.area then
      pending = surface.count_entities_filtered{area = job.area, name = "item-request-proxy", force = force}
    end
    if open + pending ~= job.last_open then job.last_open = open + pending; job.changed = game.tick end
    -- go on when built, or nearly built and stuck for two minutes, or after 20 minutes
    local stuck = open <= math.max(3, #job.ghosts * 0.03) and game.tick - (job.changed or job.t0) > 7200
    if (open == 0 and pending == 0) or stuck or game.tick - job.t0 > 72000 then
      local player = job.player and game.get_player(job.player)
      local list = table.remove(job.later, 1)
      local made, r = {}, {wires = 0, wires_failed = 0}
      local ghosts = {}
      for _, i in ipairs(list or {}) do
        local e = job.plan.entities[i]
        clear_area(surface, force, e, false, player)
        local ent = place_one(surface, force, e, false, player, true)
        if ent then made[i] = ent; ghosts[#ghosts + 1] = ent end
      end
      for _, w in ipairs(job.plan.wires or {}) do
        local a, b = made[w[1]], made[w[2]]
        if a or b then
          a = a or find_built(surface, job.plan.entities[w[1]])
          b = b or find_built(surface, job.plan.entities[w[2]])
          wire(a, b, r)
        end
      end
      local done_stage = job.stage
      job.stage = job.stage + 1
      job.ghosts, job.t0, job.changed, job.last_open = ghosts, game.tick, game.tick, nil
      if #job.later == 0 then table.remove(jobs, ji) end
      local msg = string.format("Factorio Design AI: stage %d built (%d left open); stage %d: %d ghosts.",
                                done_stage, open, done_stage + 1, #ghosts)
      if player then player.print(msg) end
      storage.fda_events = storage.fda_events or {}
      table.insert(storage.fda_events, {tick = game.tick, stage = done_stage + 1, placed = #ghosts, open = open})
    end
  end
end

-- Ghosts carry their recipe in tags; when a robot or the player builds them, set it (fallback for
-- game versions where a ghost's recipe cannot be set directly).
function M.on_built(event)
  local ent = event.entity
  local tags = event.tags
  if ent and ent.valid and tags and tags.fda_recipe and ent.type == "assembling-machine" then
    local ok, rc = pcall(function() return ent.get_recipe() end)
    if not (ok and rc) then pcall(function() ent.set_recipe(tags.fda_recipe) end) end
  end
  if ent and ent.valid and tags and tags.fda_prio and ent.type == "splitter" then
    pcall(function() ent.splitter_output_priority = tags.fda_prio end)
  end
  if ent and ent.valid and tags and tags.fda_stop and ent.type == "train-stop" then
    pcall(function() ent.backer_name = tags.fda_stop end)
  end
  if ent and ent.valid and tags and tags.fda_sched and ent.train then
    start_train(ent, tags.fda_sched, 3)
  end
end

-- Turn every ghost of this force in the area into a real entity (used by the test harness to
-- stand in for construction robots after a ghost-mode apply).
function M.revive_ghosts(surface, force, area)
  local n = 0
  for _, g in pairs(surface.find_entities_filtered{area = area, name = "entity-ghost", force = force}) do
    local ok, _, ent = pcall(function() return g.revive{raise_revive = true} end)
    if ok then n = n + 1 end
  end
  return n
end

return M
