-- factorio-design-ai blueprint bench: measure a blueprint's real output with its extracted ports.
-- bench.lua (generated) returns { warmup=ticks, measure=ticks, benches = {
--   {id=, bp=<string>, ref={x,y} (min entity centre in blueprint coords),
--    inputs={{x,y,items={...}}}, outputs={{x,y}}, expect={item=rate_per_min,...}} } }
-- Each bench gets its own lab-tile surface. The blueprint is built (ghost -> revive), module
-- requests are fulfilled, an electric-energy-interface is wired to one of its poles, burner
-- entities get coal, input port belts are kept full, output port belts are emptied every tick.
-- Measured = per-surface production statistics over the measure window.
local ok, cfg = pcall(require, "bench")
if not ok or type(cfg) ~= "table" then cfg = nil end

local function out(text, append) helpers.write_file("fda-bench.txt", text, append) end

local function setup(k, b)
  local s = game.create_surface("bench" .. k, {width = 1024, height = 1024, peaceful_mode = true})
  s.generate_with_lab_tiles = true
  s.always_day = true
  s.request_to_generate_chunks({0, 0}, 8)
  s.force_generate_chunk_requests()
  local inv = game.create_inventory(1)
  local st = inv[1]
  local rc = st.import_stack(b.bp)
  if rc == -1 or not st.is_blueprint then inv.destroy() return {err = "import " .. rc} end
  local built = st.build_blueprint{surface = s, force = "player", position = {0, 0},
                                   build_mode = defines.build_mode.superforced}
  inv.destroy()
  local ents, failed = {}, 0
  for _, g in pairs(built) do
    if g.valid then
      if g.type == "entity-ghost" or g.type == "tile-ghost" then
        local _, e = g.revive()
        if e and e.valid then ents[#ents + 1] = e elseif g.type == "entity-ghost" then failed = failed + 1 end
      else
        ents[#ents + 1] = g
      end
    end
  end
  -- fulfil module / item requests
  local modules = 0
  for _, p in pairs(s.find_entities_filtered{type = "item-request-proxy"}) do
    local t = p.proxy_target
    if t and t.valid then
      for _, r in pairs(p.item_requests or {}) do
        local mi = t.get_module_inventory and t.get_module_inventory()
        local n = 0
        if mi then n = mi.insert{name = r.name, count = r.count, quality = r.quality} end
        if n == 0 then n = t.insert{name = r.name, count = r.count, quality = r.quality} end
        modules = modules + n
      end
    end
    p.destroy()
  end
  -- translate blueprint coordinates to world coordinates
  local mx, my
  for _, e in pairs(ents) do
    if e.valid and e.type ~= "tile-ghost" and e.position then
      mx = (mx == nil or e.position.x < mx) and e.position.x or mx
      my = (my == nil or e.position.y < my) and e.position.y or my
    end
  end
  if not mx then return {err = "nothing built"} end
  local ox, oy = mx - b.ref[1], my - b.ref[2]
  -- power
  local pole = nil
  for _, e in pairs(ents) do
    if e.valid and e.type == "electric-pole" and not pole then pole = e end
  end
  local powered = false
  if pole then
    -- outside the blueprint: up-left of its minimum entity centre
    local px, py = math.floor(mx) - 12, math.floor(my) - 12
    local eei = s.create_entity{name = "electric-energy-interface", position = {px, py}, force = "player"}
    local p2 = s.create_entity{name = "medium-electric-pole", position = {px + 2.5, py + 2.5}, force = "player"}
    if eei and p2 then
      eei.power_production = 1e12
      eei.electric_buffer_size = 1e12
      local a = p2.get_wire_connector(defines.wire_connector_id.pole_copper, true)
      local c = pole.get_wire_connector(defines.wire_connector_id.pole_copper, true)
      powered = a.connect_to(c, false) or a.is_connected_to(c)
    end
  end
  local function belt_at(x, y)
    local cx, cy = x + ox + 0.5, y + oy + 0.5
    local es = s.find_entities_filtered{area = {{cx - 0.2, cy - 0.2}, {cx + 0.2, cy + 0.2}},
                                        type = {"transport-belt", "underground-belt", "splitter", "loader", "loader-1x1"}}
    return es[1]
  end
  local ins, outs, missing = {}, {}, 0
  for _, p in ipairs(b.inputs) do
    local e = belt_at(p[1], p[2])
    if e then ins[#ins + 1] = {e = e, items = p.items, lanes = p.lanes or {1, 2}, turn = 0} else missing = missing + 1 end
  end
  local drains = {}
  for _, p in ipairs(b.drains or {}) do
    local e = belt_at(p[1], p[2])
    if e then drains[#drains + 1] = {e = e} end
  end
  for _, p in ipairs(b.outputs) do
    local e = belt_at(p[1], p[2])
    if e then outs[#outs + 1] = {e = e} else missing = missing + 1 end
  end
  local burners = {}
  for _, e in pairs(ents) do
    if e.valid and e.burner then burners[#burners + 1] = e end
  end
  return {surface = s, ents = ents, failed = failed, modules = modules, powered = powered, has_pole = pole ~= nil,
          ins = ins, outs = outs, drains = drains, missing = missing, burners = burners, sunk = {}, drained = {}}
end

-- every needed item is offered on every allowed lane in turn; consumers pick what they need and
-- the rest leaves through the drains, so a wrongly guessed item can never jam the design
local function feed(st)
  for _, p in ipairs(st.ins) do
    if p.e.valid then
      for _, li in ipairs(p.lanes) do
        if li <= p.e.get_max_transport_line_index() then
          local line = p.e.get_transport_line(li)
          for _ = 1, 4 do
            if not line.can_insert_at_back() then break end
            p.turn = p.turn % #p.items + 1
            line.insert_at_back{name = p.items[p.turn], count = 1}
          end
        end
      end
    end
  end
end

local function drain(st)
  for _, p in ipairs(st.drains) do
    if p.e.valid then
      for li = 1, p.e.get_max_transport_line_index() do
        local line = p.e.get_transport_line(li)
        for _, c in pairs(line.get_contents()) do st.drained[c.name] = (st.drained[c.name] or 0) + c.count end
        line.clear()
      end
    end
  end
end

local function sink(st)
  for _, p in ipairs(st.outs) do
    if p.e.valid then
      for li = 1, p.e.get_max_transport_line_index() do
        local line = p.e.get_transport_line(li)
        for _, c in pairs(line.get_contents()) do
          st.sunk[c.name] = (st.sunk[c.name] or 0) + c.count
        end
        line.clear()
      end
    end
  end
end

script.on_init(function()
  if not cfg then return end
  -- blueprints are judged as designs, not as a progression state: unlock every recipe
  game.forces["player"].research_all_technologies()
  storage.benches = {}
  storage.errors = {}
  local lines = {}
  for k, b in ipairs(cfg.benches) do
    local okb, st = pcall(setup, k, b)
    if not okb then st = {err = "lua: " .. tostring(st)} end
    st.id = b.id
    storage.benches[k] = st
    lines[#lines + 1] = string.format("SETUP\t%s\t%s\tfailed=%s\tmodules=%s\tpowered=%s\tpole=%s\tins=%d\touts=%d\tmissing=%s",
      b.id, st.err or "ok", tostring(st.failed), tostring(st.modules), tostring(st.powered), tostring(st.has_pole),
      st.ins and #st.ins or 0, st.outs and #st.outs or 0, tostring(st.missing))
  end
  storage.t0 = game.tick
  out(table.concat(lines, "\n") .. "\n", false)
end)

script.on_event(defines.events.on_tick, function()
  if not cfg or not storage.benches then return end
  local dt = game.tick - storage.t0
  for k, st in pairs(storage.benches) do
    if st.surface and not st.dead then
      local okt, err = pcall(function()
        feed(st)
        sink(st)
        drain(st)
        if dt % 600 == 1 then
          for _, e in pairs(st.burners) do
            if e.valid then local fi = e.get_fuel_inventory(); if fi then fi.insert{name = "coal", count = 20} end end
          end
        end
      end)
      if not okt then
        st.dead = true   -- stop touching this bench, keep the others running
        out("ERROR\t" .. st.id .. "\t" .. tostring(err):gsub("[\t\n]", " ") .. "\n", true)
      end
    end
  end
  local force = game.forces["player"]
  if dt == cfg.warmup or dt == cfg.warmup + cfg.measure then
    local lines = {}
    for k, st in pairs(storage.benches) do
      if st.surface then
        local stats = force.get_item_production_statistics(st.surface)
        local parts = {}
        for item, _ in pairs(cfg.benches[k].expect) do
          parts[#parts + 1] = item .. "=" .. stats.get_input_count(item)
        end
        local sunk = {}
        for name, c in pairs(st.sunk) do sunk[#sunk + 1] = name .. "=" .. c end
        local status = {}
        for _, e in pairs(st.ents) do
          if e.valid and e.status and (e.type == "assembling-machine" or e.type == "furnace") then
            local nm = "?"
            for kk, v in pairs(defines.entity_status) do if v == e.status then nm = kk end end
            status[nm] = (status[nm] or 0) + 1
          end
        end
        local ss = {}
        for kk, v in pairs(status) do ss[#ss + 1] = kk .. "=" .. v end
        lines[#lines + 1] = table.concat({(dt == cfg.warmup) and "W" or "M", st.id, table.concat(parts, ","),
                                          table.concat(sunk, ","), table.concat(ss, ",")}, "\t")
      end
    end
    out(table.concat(lines, "\n") .. "\n", true)
  end
end)
