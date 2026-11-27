-- Automated test for the factorio-design-ai mod. Run a fresh map with --benchmark:
-- tick 2: plan through the mod's remote interface (centre 0,0) and apply it;
--         fda_mode.lua returns {mode = "ghost"|"instant", product = <item>};
--         ghost mode is followed by replacing robots: trees marked for deconstruction are removed
--         and all ghosts revived, so recipes/wires carried by the ghosts are what gets tested.
-- then every 3600 ticks: production statistics + machine status counts -> fda-modtest.txt
local ok_cfg, CFG = pcall(require, "fda_mode")
if not ok_cfg or type(CFG) ~= "table" then CFG = {mode = "instant", product = "electronic-circuit"} end
local MODE, PRODUCT = CFG.mode, CFG.product
local STAT_EVERY = 3600
local ITEMS = {"iron-ore", "copper-ore", "iron-plate", "copper-plate", "copper-cable", "electronic-circuit",
               "iron-gear-wheel", "transport-belt", "inserter", "automation-science-pack", "logistic-science-pack"}
local F = "fda-modtest.txt"

local function out(t, append) helpers.write_file(F, t, append) end

local function status_name(code)
  for k, v in pairs(defines.entity_status) do if v == code then return k end end
  return tostring(code)
end

local function run()
  local s = game.surfaces.nauvis
  for _, e in pairs(s.find_entities_filtered{force = "enemy", area = {{-500, -500}, {500, 500}}}) do e.destroy() end
  out("MODE\t" .. MODE .. "\tproduct=" .. PRODUCT .. "\tseed=" .. s.map_gen_settings.seed .. "\tmod=" ..
      tostring(remote.call("factorio-design-ai", "version")) .. "\n", false)
  -- a fresh map has not researched the science-pack recipes; unlock what the block needs
  -- (stands in for the player's research; the mod refuses to plan without it)
  local probe = remote.call("factorio-design-ai", "plan", s.index, {x = 0, y = 0}, 48, false, PRODUCT)
  if probe.missing_recipes then
    for _, r in ipairs(probe.missing_recipes) do game.forces.player.recipes[r].enabled = true end
    out("UNLOCKED\t" .. table.concat(probe.missing_recipes, ",") .. "\n", true)
  end
  local prof = helpers.create_profiler()
  local plan = remote.call("factorio-design-ai", "plan", s.index, {x = 0, y = 0}, 128, true, PRODUCT)
  prof.stop()
  out({"", "PLANTIME\t", prof, "\n"}, true)
  if plan.error then
    out("PLANFAIL\t" .. plan.error .. "\n", true)
    storage.done = true
    return
  end
  local lines = {string.format("PLAN\tentities=%d\twires=%d", #plan.entities, #plan.wires)}
  for _, n in ipairs(plan.notes) do lines[#lines + 1] = "NOTE\t" .. n end
  out(table.concat(lines, "\n") .. "\n", true)
  local r = remote.call("factorio-design-ai", "apply", plan, "player", MODE)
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
end

local function stats()
  local s = game.surfaces.nauvis
  local st = game.forces.player.get_item_production_statistics(s)
  local parts = {string.format("T\t%d\tdaytime=%.3f", game.tick - storage.t0, s.daytime)}
  for _, it in ipairs(ITEMS) do
    parts[#parts + 1] = string.format("%s=%d/%d", it, st.get_input_count(it), st.get_output_count(it))
  end
  local counts = {}
  for _, e in pairs(storage.ents) do
    if e.valid and e.status then
      local k = e.name .. ":" .. status_name(e.status)
      counts[k] = (counts[k] or 0) + 1
    end
  end
  local cs = {}
  for k, v in pairs(counts) do cs[#cs + 1] = k .. "=" .. v end
  table.sort(cs)
  out(table.concat(parts, "\t") .. "\nSTATUS\t" .. table.concat(cs, "\t") .. "\n", true)
end

script.on_event(defines.events.on_tick, function()
  if game.tick < 2 then return end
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
