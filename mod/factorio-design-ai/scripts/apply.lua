-- Places a plan on a surface, either as ghosts (normal play: robots or the player build them)
-- or instantly (cheat/editor/testing). Positions in a plan are absolute map positions.
local M = {}

local function clear_area(surface, force, e, instant, player)
  local hw, hh = e.w / 2, e.h / 2
  local area = {{e.x - hw + 0.05, e.y - hh + 0.05}, {e.x + hw - 0.05, e.y + hh - 0.05}}
  local n = 0
  for _, o in pairs(surface.find_entities_filtered{area = area, type = {"tree", "simple-entity", "item-entity"}}) do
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

-- plan = {entities = {{name, x, y, w, h, dir, recipe}}, wires = {{i, j}}}
-- opts = {mode = "ghost"|"instant", player = LuaPlayer|nil}
function M.apply(surface, force, plan, opts)
  opts = opts or {}
  local instant = opts.mode == "instant"
  local player = opts.player
  local r = {placed = 0, failed = 0, cleared = 0, recipes_failed = 0, wires = 0, wires_failed = 0, errors = {}}
  local made = {}
  for i, e in ipairs(plan.entities) do
    r.cleared = r.cleared + clear_area(surface, force, e, instant, player)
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
    local ok, ent = pcall(surface.create_entity, params)
    if ok and ent then
      made[i] = ent
      r.placed = r.placed + 1
      -- instant build is a cheat anyway: give steam power its starting coal (ghost mode asks the player)
      if instant and (e.name == "boiler" or e.name == "burner-inserter") then
        pcall(function() ent.insert{name = "coal", count = e.name == "boiler" and 20 or 5} end)
      end
      if e.prio then pcall(function() ent.splitter_output_priority = e.prio end) end
      if e.recipe then
        local cur
        pcall(function() local rc = ent.get_recipe(); cur = rc and rc.name end)
        if cur ~= e.recipe and not set_recipe(ent, e.recipe) then r.recipes_failed = r.recipes_failed + 1 end
      end
    else
      r.failed = r.failed + 1
      if #r.errors < 10 then r.errors[#r.errors + 1] = e.name .. " @ " .. e.x .. "," .. e.y .. ": " .. tostring(ent) end
    end
  end
  for _, w in ipairs(plan.wires or {}) do
    local a, b = made[w[1]], made[w[2]]
    local ca, cb = a and connector(a), b and connector(b)
    if ca and cb then
      local ok = pcall(function() ca.connect_to(cb, false) end)
      if ok then r.wires = r.wires + 1 else r.wires_failed = r.wires_failed + 1 end
    else
      r.wires_failed = r.wires_failed + 1
    end
  end
  return r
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
