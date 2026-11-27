-- factorio-design-ai simulation harness (PoC: random map -> placed factory -> measured output).
--
-- Stage 1, map creation (on_init): scan the map around spawn and write fda-scan.txt
--   R <name> <x> <y> <amount>   resource entity
--   W <x> <y>                   non-buildable (water-like) tile
--   C <x1> <y1> <x2> <y2>       cliff bounding box
-- Stage 2, the save is run again (benchmark) with fda_plan.lua present: on the first tick the
--   plan is built (ghost -> revive, so placement rules are the game's own), then every
--   STAT_EVERY ticks production statistics and machine status counts go to fda-stats.txt.
-- require must happen while control.lua is parsed.
local has_plan, plan = pcall(require, "fda_plan")
if not has_plan or type(plan) ~= "table" then plan = nil end

local SCAN_RADIUS_CHUNKS = 7
local STAT_EVERY = 3600
local ITEMS = {"iron-ore", "copper-ore", "iron-plate", "copper-plate", "copper-cable", "electronic-circuit"}
local WATER = {"water", "deepwater", "water-green", "deepwater-green", "water-shallow", "water-mud", "out-of-map"}

local function out(file, text, append) helpers.write_file(file, text, append or false) end

local function scan()
  local s = game.surfaces["nauvis"]
  s.request_to_generate_chunks({0, 0}, SCAN_RADIUS_CHUNKS)
  s.force_generate_chunk_requests()
  local r = SCAN_RADIUS_CHUNKS * 32
  local area = {{-r, -r}, {r, r}}
  local lines = {"S\t" .. tostring(s.map_gen_settings.seed) .. "\t" .. r}
  for _, e in pairs(s.find_entities_filtered{area = area, type = "resource"}) do
    lines[#lines + 1] = string.format("R\t%s\t%.1f\t%.1f\t%d", e.name, e.position.x, e.position.y, e.amount)
  end
  for _, t in pairs(s.find_tiles_filtered{area = area, name = WATER}) do
    lines[#lines + 1] = string.format("W\t%d\t%d", t.position.x, t.position.y)
  end
  for _, c in pairs(s.find_entities_filtered{area = area, type = "cliff"}) do
    local b = c.bounding_box
    lines[#lines + 1] = string.format("C\t%.1f\t%.1f\t%.1f\t%.1f", b.left_top.x, b.left_top.y, b.right_bottom.x, b.right_bottom.y)
  end
  out("fda-scan.txt", table.concat(lines, "\n") .. "\n")
end

local function status_name(code)
  for k, v in pairs(defines.entity_status) do if v == code then return k end end
  return tostring(code)
end

local function clear(s, x1, y1, x2, y2)
  for _, e in pairs(s.find_entities_filtered{area = {{x1, y1}, {x2, y2}}, type = {"tree", "simple-entity", "fish"}}) do
    e.destroy()
  end
end

local function build()
  local s = game.surfaces["nauvis"]
  local log = {}
  -- no enemies attack in this PoC (peaceful map); remove nearby bases so pollution cannot matter
  for _, e in pairs(s.find_entities_filtered{force = "enemy", area = {{-400, -400}, {400, 400}}}) do e.destroy() end
  local built, failed, ents = 0, 0, {}
  for i, p in ipairs(plan.entities) do
    local hw, hh = p.w / 2, p.h / 2
    clear(s, p.x - hw, p.y - hh, p.x + hw, p.y + hh)
    local ghost = s.create_entity{name = "entity-ghost", inner_name = p.name, position = {p.x, p.y},
                                  direction = p.dir or 0, force = "player"}
    local ent = nil
    if ghost then
      local _, revived = ghost.revive()
      ent = revived
    end
    if ent and ent.valid then
      if p.recipe then ent.set_recipe(p.recipe) end
      ents[i] = ent
      built = built + 1
    else
      failed = failed + 1
      if failed <= 20 then
        log[#log + 1] = string.format("FAIL\t%s\t%.1f\t%.1f\t%s", p.name, p.x, p.y, ghost and "revive" or "ghost")
      end
    end
  end
  local wired, wire_fail = 0, 0
  for _, w in ipairs(plan.wires or {}) do
    local a, b = ents[w[1]], ents[w[2]]
    if a and b then
      local ca = a.get_wire_connector(defines.wire_connector_id.pole_copper, true)
      local cb = b.get_wire_connector(defines.wire_connector_id.pole_copper, true)
      if ca.connect_to(cb, false) or ca.is_connected_to(cb) then wired = wired + 1 else wire_fail = wire_fail + 1 end
    else
      wire_fail = wire_fail + 1
    end
  end
  storage.ents = ents
  storage.t0 = game.tick
  storage.built = true
  log[#log + 1] = string.format("BUILD\tbuilt=%d\tfailed=%d\twires=%d\twire_fail=%d\ttick=%d\tdaytime=%.3f",
                                built, failed, wired, wire_fail, game.tick, s.daytime)
  out("fda-stats.txt", table.concat(log, "\n") .. "\n")
end

local function stats()
  local s = game.surfaces["nauvis"]
  local st = game.forces["player"].get_item_production_statistics(s)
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
  out("fda-stats.txt", table.concat(parts, "\t") .. "\nSTATUS\t" .. table.concat(cs, "\t") .. "\n", true)
end

script.on_init(function()
  if not plan then scan() end
end)

script.on_event(defines.events.on_tick, function()
  if not plan then return end
  if not storage.built then build() return end
  local dt = game.tick - storage.t0
  if dt > 0 and dt % STAT_EVERY == 0 then stats() end
end)
