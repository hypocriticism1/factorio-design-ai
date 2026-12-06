-- Factorio Design AI: scan the map around the player, plan a factory for one product (mining ->
-- smelting -> assembly, belts, poles, steam or solar power) with the buildings the force has
-- researched, preview it, and place it as ghosts (or instantly with cheats/editor/map setting).
local planner = require("scripts.planner")
local applier = require("scripts.apply")

local DEFAULT_RADIUS = 128
local PRODUCTS = {"electronic-circuit", "automation-science-pack", "logistic-science-pack", "military-science-pack",
                  "chemical-science-pack", "production-science-pack", "utility-science-pack", "plastic-bar"}
local COLORS = {
  ["transport-belt"] = {0.9, 0.75, 0.1}, ["electric-mining-drill"] = {0.2, 0.6, 1.0},
  ["electric-furnace"] = {1.0, 0.4, 0.2}, ["assembling-machine-2"] = {0.3, 0.9, 0.3},
  ["fast-inserter"] = {0.6, 0.6, 1.0}, ["medium-electric-pole"] = {0.8, 0.8, 0.8},
  ["substation"] = {0.8, 0.8, 0.8}, ["solar-panel"] = {0.3, 0.3, 0.6}, ["accumulator"] = {0.5, 0.5, 0.5},
  ["iron-chest"] = {0.7, 0.5, 0.3}, ["assembling-machine-1"] = {0.3, 0.9, 0.3}, ["inserter"] = {0.6, 0.6, 1.0},
  ["small-electric-pole"] = {0.8, 0.8, 0.8}, ["stone-furnace"] = {1.0, 0.4, 0.2}, ["steel-furnace"] = {1.0, 0.4, 0.2},
  ["boiler"] = {1, 1, 1}, ["steam-engine"] = {0.7, 0.7, 0.8}, ["offshore-pump"] = {0, 1, 1}, ["pipe"] = {0, 0.7, 0.7},
  ["burner-inserter"] = {1, 0.3, 0.3}, pumpjack = {0.4, 0.3, 0.6}, ["oil-refinery"] = {0.5, 0.5, 0.6},
  ["chemical-plant"] = {0.4, 0.6, 0.6}, ["pipe-to-ground"] = {0, 0.7, 0.7}, pump = {0, 0.5, 0.9}, ["underground-belt"] = {0.6, 0.45, 0.05}, ["long-handed-inserter"] = {0.9, 0.3, 0.3}, splitter = {0.9, 0.8, 0.1},
}
local POWERS = {"steam", "solar", "none"}

local function pstate(index)
  storage.players = storage.players or {}
  local s = storage.players[index]
  if not s then
    s = {radius = DEFAULT_RADIUS, power = "steam", mode = "ghost", product = PRODUCTS[1], render = {}}
    storage.players[index] = s
  end
  return s
end

local function instant_allowed(player)
  if player.cheat_mode or player.controller_type == defines.controllers.editor then return true end
  local st = settings.global["fda-allow-instant-build"]
  return st and st.value or false
end

---------------------------------------------------------------------------- core (shared by GUI, commands, remote)
-- Pick the buildings from what the force has researched. Returns kit, missing-recipe list, notes.
local function make_kit(force, power)
  local function en(r) local fr = force.recipes[r]; return fr and fr.enabled end
  local kit, miss, notes = {}, {}, {}
  if en("assembling-machine-2") and en("fast-inserter") and en("medium-electric-pole") then
    kit.tier = "mid"
  else
    kit.tier = "early"
    for _, r in ipairs({"assembling-machine-1", "inserter", "small-electric-pole"}) do
      if not en(r) then miss[#miss + 1] = r end
    end
  end
  if kit.tier == "mid" and en("electric-furnace") then kit.furnace = "electric-furnace"
  elseif en("steel-furnace") then kit.furnace = "steel-furnace"
  else kit.furnace = "stone-furnace" end
  kit.pole = en("medium-electric-pole") and "medium-electric-pole" or "small-electric-pole"
  -- coal-fuelled furnaces: long-handed inserters (both-sided, shorter mining columns) need medium poles
  if kit.furnace ~= "electric-furnace" and kit.pole == "medium-electric-pole" and en("long-handed-inserter") then
    kit.coal_feed = "long"
  end
  kit.ins = en("fast-inserter") and "fast-inserter" or "inserter"
  kit.ug = en("underground-belt") or nil       -- belts may cross belts underground
  kit.split = en("splitter") or nil            -- one ore column may feed several blocks
  kit.pump = en("pump") or nil                 -- pumps split long pipelines
  if not en("electric-mining-drill") then miss[#miss + 1] = "electric-mining-drill" end
  power = power or "steam"
  if power == "solar" and not (en("solar-panel") and en("accumulator") and en("substation") and en("medium-electric-pole")) then
    notes[#notes + 1] = "solar power needs solar panels, accumulators and substations researched: using steam"
    power = "steam"
  end
  if power == "steam" then
    for _, r in ipairs({"offshore-pump", "boiler", "steam-engine", "pipe"}) do
      if not en(r) then miss[#miss + 1] = r end
    end
  end
  kit.power = power
  -- construction robots build the plan from a hub (robot mode)
  kit.can_robots = (en("roboport") and en("construction-robot") and en("storage-chest")) or nil
  kit.bootsolar = (en("solar-panel") and en("accumulator")) or nil
  -- trains for far oil fields
  kit.rail = (en("rail") and en("locomotive") and en("fluid-wagon") and en("train-stop") and en("pump")
              and en("storage-tank") and en("pipe-to-ground")) or nil
  return kit, miss, notes
end

local function kit_text(kit)
  return string.format("%s blocks, %s%s, %s, %s, %s power", kit.tier, kit.furnace,
                       kit.coal_feed == "long" and " (long-handed coal feed)" or "", kit.ins, kit.pole, kit.power)
    .. (kit.ug and ", underground belts" or "") .. (kit.split and ", splitters" or "")
end

local function missing_recipes(force, product, tier)
  local miss = {}
  for _, r in ipairs(planner.recipes(product, tier)) do
    local fr = force.recipes[r]
    if not (fr and fr.enabled) then miss[#miss + 1] = r end
  end
  return miss
end

-- opts: {power = "steam"|"solar"|"none", kit = override}
local function make_plan(surface, force, center, radius, opts, product)
  product = product or PRODUCTS[1]
  opts = opts or {}
  -- (steam stays possible: robots keep the boilers fed from a coal reserve in the hub)
  local kit, miss, knotes = make_kit(force, opts.power)
  if opts.kit then kit = opts.kit end
  if opts.robots then
    if not kit.can_robots then
      return nil, "robot construction needs roboports, construction robots and storage chests researched", {}
    end
    if not kit.bootsolar then
      return nil, "robot construction needs solar panels and accumulators researched: they power the robot hub until the factory's power plant runs", {}
    end
    kit.robots = true
  end
  for _, r in ipairs(missing_recipes(force, product, kit.tier)) do miss[#miss + 1] = r end
  if #miss > 0 then
    return nil, "research these recipes first: " .. table.concat(miss, ", "), miss
  end
  -- big factories need more ore than the default circle holds
  radius = math.max(radius, ({["production-science-pack"] = 200, ["utility-science-pack"] = 200})[product] or 0)
  local t_gen = helpers.create_profiler()
  surface.request_to_generate_chunks(center, math.ceil((radius + 110) / 32))
  surface.force_generate_chunk_requests()
  t_gen.stop()
  local t_scan = helpers.create_profiler()
  local sc = planner.scan(surface, center, radius + 100, force)
  local graph = planner.graph(product, kit.tier)
  if graph then
    for _, e in ipairs(graph.edges) do
      if e.item == "crude-oil" then
        -- oil is often far away: look for it in the explored map, out to 1000 tiles
        if not planner.scan_oil(sc, surface, 1000, e.rate) then
          return nil, "no crude oil found in the explored map (within 1000 tiles)", {}
        end
        break
      end
    end
  end
  t_scan.stop()
  local t_plan = helpers.create_profiler()
  local p, err
  if graph then
    p, err = planner.plan_graph(sc, graph, kit)
  elseif planner.block(product, kit.tier) then
    p, err = planner.plan_factory(sc, product, {kit = kit})
  else
    return nil, "this product needs mid-game buildings (assembling machine 2, fast inserters, medium poles)"
  end
  t_plan.stop()
  if not p then return nil, err, nil, {gen = t_gen, scan = t_scan, plan = t_plan, steps = planner.steps} end
  local ents = {}
  for i, e in ipairs(p.ents) do
    ents[i] = {name = e.name, x = e.x, y = e.y, w = e.w, h = e.h, dir = e.dir, recipe = e.recipe, ug = e.ug, prio = e.prio,
               stage = e.stage, hub = e.hub, early = e.early, clear = e.clear, train = e.train,
               stop_name = e.stop_name, fuel_chest = e.fuel_chest}
  end
  local x1, y1, x2, y2 = math.huge, math.huge, -math.huge, -math.huge
  for _, e in ipairs(ents) do
    x1 = math.min(x1, e.x - e.w / 2); y1 = math.min(y1, e.y - e.h / 2)
    x2 = math.max(x2, e.x + e.w / 2); y2 = math.max(y2, e.y + e.h / 2)
  end
  local notes = {kit_text(kit)}
  for _, n in ipairs(knotes) do notes[#notes + 1] = n end
  for _, n in ipairs(p.notes) do notes[#notes + 1] = n end
  local block = graph or planner.block(product, kit.tier)
  return {surface = surface.index, entities = ents, wires = p.wire_list or {}, notes = notes, kit = kit,
          product = product, rate_per_min = block.rate_per_min,
          block_at = p.block_at, probes = p.probes, robots = kit.robots, area = {{x1, y1}, {x2, y2}}, enemies = sc.enemies, removable = sc.removable,
          timing = {gen = t_gen, scan = t_scan, plan = t_plan, steps = planner.steps}}
end

local function clear_preview(s)
  for _, r in pairs(s.render or {}) do if r.valid then r.destroy() end end
  s.render = {}
end

local function draw_preview(player, s)
  clear_preview(s)
  local plan = s.plan
  if not plan then return end
  local surface = game.surfaces[plan.surface]
  for _, e in ipairs(plan.entities) do
    local c = COLORS[e.name] or {1, 1, 1}
    s.render[#s.render + 1] = rendering.draw_rectangle{
      color = {c[1] * 0.5, c[2] * 0.5, c[3] * 0.5, 0.5}, filled = true, surface = surface, players = {player},
      left_top = {e.x - e.w / 2 + 0.1, e.y - e.h / 2 + 0.1}, right_bottom = {e.x + e.w / 2 - 0.1, e.y + e.h / 2 - 0.1}}
  end
  s.render[#s.render + 1] = rendering.draw_rectangle{color = {0, 1, 0, 1}, width = 3, filled = false,
    surface = surface, players = {player}, left_top = plan.area[1], right_bottom = plan.area[2]}
end

---------------------------------------------------------------------------- GUI
local function set_status(player, lines)
  local f = player.gui.screen.fda_frame
  if f and f.valid then f.fda_status.caption = table.concat(lines, "\n") end
end

local function build_gui(player)
  local s = pstate(player.index)
  if player.gui.screen.fda_frame then player.gui.screen.fda_frame.destroy() end
  local f = player.gui.screen.add{type = "frame", name = "fda_frame", direction = "vertical",
                                   caption = {"fda.title"}}
  f.auto_center = true
  local t = f.add{type = "table", column_count = 2}
  t.add{type = "label", caption = {"fda.target"}}
  local items, sel = {}, 1
  for i, name in ipairs(PRODUCTS) do
    local kit = make_kit(player.force, s.power)
    local rate = planner.products[name] and planner.products[name][kit.tier]
    items[i] = {"", "[item=" .. name .. "] ", prototypes.item[name].localised_name, " ",
                rate and {"fda.per-min", rate} or {"fda.needs-mid"}}
    if name == (s.product or PRODUCTS[1]) then sel = i end
  end
  t.add{type = "drop-down", name = "fda_product", items = items, selected_index = sel}
  t.add{type = "label", caption = {"fda.radius"}}
  t.add{type = "textfield", name = "fda_radius", text = tostring(s.radius), numeric = true,
        allow_decimal = false, allow_negative = false}.style.width = 80
  t.add{type = "label", caption = {"fda.power"}}
  local psel = 1
  for i, pw in ipairs(POWERS) do if pw == s.power then psel = i end end
  t.add{type = "drop-down", name = "fda_power", items = {{"fda.power-steam"}, {"fda.power-solar"}, {"fda.power-none"}},
        selected_index = psel}
  t.add{type = "label", caption = {"fda.mode"}}
  local allowed = instant_allowed(player)
  if not allowed and s.mode == "instant" then s.mode = "ghost" end
  -- ghost / robots for everyone; instant only where allowed (cheat)
  local modes = {"ghost", "robots"}
  local items = {{"fda.mode-ghost"}, {"fda.mode-robots"}}
  if allowed then modes[3] = "instant"; items[3] = {"fda.mode-instant"} end
  local msel = 1
  for i, m in ipairs(modes) do if m == s.mode then msel = i end end
  s.modes = modes
  t.add{type = "drop-down", name = "fda_mode", items = items, selected_index = msel}
  local b = f.add{type = "flow", name = "fda_buttons", direction = "horizontal"}
  b.add{type = "button", name = "fda_plan", caption = {"fda.plan"}}
  b.add{type = "button", name = "fda_apply", caption = {"fda.apply"}, enabled = s.plan ~= nil}
  b.add{type = "button", name = "fda_clear", caption = {"fda.clear"}}
  b.add{type = "button", name = "fda_close", caption = {"fda.close"}}
  local kit = make_kit(player.force, s.power)
  f.add{type = "label", name = "fda_kit", caption = {"fda.kit", kit_text(kit)}}.style.maximal_width = 420
  local l = f.add{type = "label", name = "fda_status", caption = {"fda.hint"}}
  l.style.single_line = false
  l.style.maximal_width = 420
end

local function toggle_gui(player)
  if player.gui.screen.fda_frame then player.gui.screen.fda_frame.destroy() else build_gui(player) end
end

local function do_plan(player)
  local s = pstate(player.index)
  local ok, plan, err = pcall(make_plan, player.surface, player.force, player.position, s.radius,
                              {power = s.power, robots = s.mode == "robots"}, s.product)
  if not ok then plan, err = nil, plan end
  if not plan then
    s.plan = nil
    clear_preview(s)
    player.print({"fda.plan-failed", tostring(err)})
    set_status(player, {"Plan failed: " .. tostring(err)})
    return
  end
  s.plan = plan
  draw_preview(player, s)
  local lines = {string.format("%d entities, %d wires, %d/min nominal", #plan.entities, #plan.wires, plan.rate_per_min)}
  for _, n in ipairs(plan.notes) do lines[#lines + 1] = n end
  if plan.enemies > 0 then lines[#lines + 1] = "warning: " .. plan.enemies .. " enemy entities within the scan radius" end
  set_status(player, lines)
  player.print({"fda.planned", #plan.entities})
  local f = player.gui.screen.fda_frame
  if f then f.fda_buttons.fda_apply.enabled = true end
end

local function do_apply(player)
  local s = pstate(player.index)
  if not s.plan then player.print({"fda.no-plan"}) return end
  local mode = s.mode
  if mode == "instant" and not instant_allowed(player) then mode = "ghost" end
  if mode == "robots" and not s.plan.robots then
    player.print({"fda.replan-robots"})
    return
  end
  if mode ~= "robots" and s.plan.robots then mode = "robots" end
  local r = applier.apply(game.surfaces[s.plan.surface], player.force, s.plan, {mode = mode, player = player})
  if mode == "robots" and #r.missing > 0 then
    local parts = {}
    for _, m in ipairs(r.missing) do parts[#parts + 1] = string.format("[item=%s] %d", m[1], m[2]) end
    player.print({"fda.robots-missing", table.concat(parts, "  ")})
    set_status(player, {"missing: " .. table.concat(parts, "  ")})
    return
  end
  clear_preview(s)
  local msg = string.format("%s: placed %d, failed %d, wires %d (failed %d), cleared %d trees/rocks",
                            mode, r.placed, r.failed, r.wires, r.wires_failed, r.cleared)
  player.print(msg)
  for _, e in ipairs(r.errors) do player.print("  " .. e) end
  if mode == "ghost" and s.plan.kit and s.plan.kit.power == "steam" then player.print({"fda.steam-start"}) end
  if mode == "robots" then player.print({"fda.robots-started", r.stage1 or 0, r.staged or 0}) end
  set_status(player, {msg})
  s.plan = nil
end

script.on_event(defines.events.on_gui_click, function(event)
  local el = event.element
  if not (el and el.valid) then return end
  local player = game.get_player(event.player_index)
  local s = pstate(player.index)
  if el.name == "fda_plan" then do_plan(player)
  elseif el.name == "fda_apply" then do_apply(player)
  elseif el.name == "fda_clear" then s.plan = nil; clear_preview(s); set_status(player, {"cleared"})
  elseif el.name == "fda_close" then player.gui.screen.fda_frame.destroy()
  end
end)

script.on_event(defines.events.on_gui_text_changed, function(event)
  if event.element.name ~= "fda_radius" then return end
  local v = tonumber(event.element.text)
  if v then pstate(event.player_index).radius = math.max(48, math.min(256, v)) end
end)


script.on_event(defines.events.on_gui_selection_state_changed, function(event)
  if event.element.name == "fda_product" then
    local s = pstate(event.player_index)
    s.product = PRODUCTS[event.element.selected_index] or PRODUCTS[1]
    s.plan = nil
    clear_preview(s)
  end
  if event.element.name == "fda_power" then
    local s = pstate(event.player_index)
    s.power = POWERS[event.element.selected_index] or "steam"
    s.plan = nil
    clear_preview(s)
    local player = game.get_player(event.player_index)
    if player.gui.screen.fda_frame then build_gui(player) end
  end
  if event.element.name == "fda_mode" then
    local s = pstate(event.player_index)
    local m = (s.modes or {"ghost", "robots", "instant"})[event.element.selected_index] or "ghost"
    if (m == "robots") ~= (s.mode == "robots") then s.plan = nil; clear_preview(s) end
    s.mode = m
  end
end)

script.on_event(defines.events.on_lua_shortcut, function(event)
  if event.prototype_name == "fda-toggle" then toggle_gui(game.get_player(event.player_index)) end
end)

script.on_event("fda-toggle", function(event) toggle_gui(game.get_player(event.player_index)) end)

for _, ev in ipairs({defines.events.on_built_entity, defines.events.on_robot_built_entity,
                     defines.events.script_raised_revive, defines.events.script_raised_built}) do
  script.on_event(ev, applier.on_built)
end

---------------------------------------------------------------------------- commands
commands.add_command("fda-plan", {"fda.cmd-plan"}, function(cmd)
  local player = game.get_player(cmd.player_index)
  if not player then return end
  for word in string.gmatch(cmd.parameter or "", "%S+") do
    local r = tonumber(word)
    if r then pstate(player.index).radius = math.max(48, math.min(256, r))
    elseif planner.products[word] then pstate(player.index).product = word end
  end
  do_plan(player)
end)

commands.add_command("fda-apply", {"fda.cmd-apply"}, function(cmd)
  local player = game.get_player(cmd.player_index)
  if player then do_apply(player) end
end)

---------------------------------------------------------------------------- remote interface
-- remote.call("factorio-design-ai", "plan", surface_index, {x=,y=}, radius, opts, product) -> plan, or {error = msg}
--     opts = {power = "steam"|"solar"|"none"}; buildings are chosen from the player force's research
-- remote.call("factorio-design-ai", "kit", force_name, power)                     -> buildings that would be used
-- remote.call("factorio-design-ai", "products")                         -> {[item] = {[tier] = items per minute}}
-- remote.call("factorio-design-ai", "apply", plan, force_name, mode)                -> result counts
-- remote.call("factorio-design-ai", "revive_ghosts", surface_index, force_name, area) -> count
-- A plan is {entities = {{name, x, y, w, h, dir, recipe}}, wires = {{i, j}}}; external tools can
-- build one themselves and pass it to "apply".
remote.add_interface("factorio-design-ai", {
  version = function() return script.active_mods["factorio-design-ai"] end,
  products = function() return planner.products end,
  kit = function(force_name, power)
    local kit, miss, notes = make_kit(game.forces[force_name or "player"], power)
    return {kit = kit, missing = miss, notes = notes}
  end,
  plan = function(surface_index, center, radius, opts, product)
    local surface = game.surfaces[surface_index or 1]
    if type(opts) ~= "table" then opts = {power = opts == false and "none" or "steam"} end
    local ok, plan, err, miss, timing = pcall(make_plan, surface, game.forces.player, center or {x = 0, y = 0},
                                              radius or DEFAULT_RADIUS, opts, product)
    if not ok then return {error = tostring(plan)} end
    return plan or {error = tostring(err), missing_recipes = miss, timing = timing}
  end,
  bill = function(plan, robots) return applier.bill(plan, robots) end,
  robot_events = function() return storage.fda_events or {} end,
  apply = function(plan, force_name, mode, opts)
    local surface = game.surfaces[plan.surface or 1]
    local force = game.forces[force_name or "player"]
    if plan.entities and not plan.entities[1].w then
      for _, e in ipairs(plan.entities) do
        local p = prototypes.entity[e.name]
        e.w, e.h = p.tile_width, p.tile_height
        if e.dir == 4 or e.dir == 12 then e.w, e.h = e.h, e.w end
      end
    end
    opts = opts or {}
    return applier.apply(surface, force, plan, {mode = mode or "ghost", free = opts.free, robots = opts.robots,
                                                player = opts.player and game.get_player(opts.player)})
  end,
  revive_ghosts = function(surface_index, force_name, area)
    return applier.revive_ghosts(game.surfaces[surface_index or 1], game.forces[force_name or "player"], area)
  end,
})

script.on_configuration_changed(function()
  for _, player in pairs(game.players) do
    if player.gui.screen.fda_frame then build_gui(player) end
  end
end)

script.on_nth_tick(120, function() applier.tick_jobs() end)
script.on_nth_tick(300, function() applier.tick_feed() end)
