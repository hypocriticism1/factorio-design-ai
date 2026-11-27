"""Static extraction of a blueprint's belt interfaces (input / output ports).

Model
  * Belt graph over tiles: transport-belt (front tile), underground-belt pairs (input -> nearest
    matching output within max_distance), splitters (2 tiles wide, both front tiles), loaders
    are treated as ports themselves.
  * Inserters: pickup tile = 1 (long-handed 2) tiles on the side the inserter faces, drop tile =
    the opposite side (convention verified in-game: direction NORTH picks up from y-1).
    Mining drills drop onto the tile in front.
  * A chain is the set of belt tiles reachable downstream from a start belt.
  * INPUT port: a belt with no belt feeding it and nothing dropping onto it whose upstream tile
    is empty. Its items = ingredients of machines that inserters take from its chain, restricted
    to the blueprint's net inputs (so intermediate items made inside are not listed).
  * OUTPUT port: a belt end (no successor) whose downstream tile is empty and whose chain
    receives products dropped by machines (restricted to the blueprint's net outputs).
  * Furnaces store no recipe: their input ore is "UNKNOWN_ORE" unless the label says otherwise.
Everything is in the blueprint's own coordinates; directions are normalised to 16-way.
"""
from __future__ import annotations

import math
from collections import defaultdict, deque

from ..gamedata import load
from ..parsers.versions import GameVersion, migrate_entity_name, migrate_recipe_name, to_16dir

VEC = {0: (0, -1), 4: (1, 0), 8: (0, 1), 12: (-1, 0)}
UG_REACH = {"underground-belt": 5, "fast-underground-belt": 7, "express-underground-belt": 9,
            "turbo-underground-belt": 11}
ORE_HINTS = {"iron": "iron-ore", "铁": "iron-ore", "copper": "copper-ore", "铜": "copper-ore",
             "stone": "stone", "石": "stone", "steel": "iron-plate", "钢": "iron-plate"}


def _tile(x, y):
    return (math.floor(x), math.floor(y))


def _results(rec):
    out = []
    for r in rec.get("results", []):
        if isinstance(r, dict) and r.get("name"):
            out.append(r["name"])
    return out


def _ingredients(rec):
    return [i["name"] for i in rec.get("ingredients", []) if isinstance(i, dict) and i.get("name")]


def extract(body: dict, version: GameVersion | None, analysis=None, text: str = "") -> dict:
    gd = load()
    ents = body.get("entities") or []
    belt_at: dict = {}        # tile -> (index, kind, dir)
    occupied: dict = {}       # tile -> index
    info = []
    for i, e in enumerate(ents):
        name = migrate_entity_name(e.get("name", ""), version)
        p = e.get("position") or {}
        x, y = float(p.get("x", 0)), float(p.get("y", 0))
        d = to_16dir(e.get("direction", 0), version)
        proto = gd.entities.get(name, {})
        typ = proto.get("type")
        w, h = gd.size(name, d)
        tiles = [(math.floor(x - w / 2) + a, math.floor(y - h / 2) + b) for a in range(w) for b in range(h)]
        info.append({"name": name, "type": typ, "x": x, "y": y, "dir": d, "tiles": tiles,
                     "recipe": migrate_recipe_name(e["recipe"], version) if e.get("recipe") else None,
                     "ug": e.get("type")})
        for t in tiles:
            occupied[t] = i
            if typ in ("transport-belt", "underground-belt", "splitter", "loader", "loader-1x1", "linked-belt"):
                belt_at[t] = i
    # (belt-less blueprints still get chest / fluid ports below)

    # successors per belt tile
    succ = defaultdict(set)
    for t, i in belt_at.items():
        inf = info[i]
        d = inf["dir"] if inf["dir"] in VEC else (inf["dir"] // 4) * 4
        vx, vy = VEC.get(d, (0, 1))
        typ = inf["type"]
        if typ == "underground-belt" and inf["ug"] == "input":
            reach = UG_REACH.get(inf["name"], 5)
            for k in range(1, reach + 1):
                nt = (t[0] + vx * k, t[1] + vy * k)
                j = belt_at.get(nt)
                if j is not None and info[j]["type"] == "underground-belt" and info[j]["name"] == inf["name"]:
                    if info[j]["ug"] == "output":
                        succ[t].add(nt)
                        break
                    if info[j]["ug"] == "input":
                        break
            continue
        if typ == "splitter":
            for st in inf["tiles"]:
                succ[st].update(inf["tiles"])   # lanes mix inside a splitter
        nt = (t[0] + vx, t[1] + vy)
        j = belt_at.get(nt)
        if j is not None and j != i:
            jd = info[j]["dir"]
            opposite = (jd - d) % 16 == 8
            if info[j]["type"] == "underground-belt" and info[j]["ug"] == "output":
                continue   # an underground exit cannot be fed from behind
            if not opposite:
                succ[t].add(nt)
    pred = defaultdict(set)
    for t, ns in succ.items():
        for n in ns:
            if n != t:
                pred[n].add(t)

    # inserter pickup/drop and drill drops
    picks = defaultdict(list)   # belt tile -> machine index it feeds
    drop_lane = defaultdict(set)  # belt tile -> lanes that inserters drop onto
    drops = defaultdict(list)   # belt tile -> machine index that feeds it
    for i, inf in enumerate(info):
        if inf["type"] == "inserter":
            reach = 2 if "long-handed" in inf["name"] else 1
            vx, vy = VEC.get(inf["dir"], (0, -1))
            tx, ty = _tile(inf["x"], inf["y"])
            pick = (tx + vx * reach, ty + vy * reach)
            drop = (tx - vx * reach, ty - vy * reach)
            src, dst = occupied.get(pick), occupied.get(drop)
            if pick in belt_at and dst is not None:
                picks[pick].append(dst)
            if drop in belt_at and src is not None:
                drops[drop].append(src)
                bd = info[belt_at[drop]]["dir"]
                bx_, by_ = VEC.get((bd // 4) * 4, (0, 1))
                ox_, oy_ = tx - drop[0], ty - drop[1]          # inserter relative to the belt tile
                cross = bx_ * oy_ - by_ * ox_
                # an inserter drops on the far lane: inserter on the right side (cross > 0) -> left lane (1)
                drop_lane[drop].add(1 if cross > 0 else 2)
        elif inf["type"] == "mining-drill":
            vx, vy = VEC.get(inf["dir"], (0, -1))
            tx, ty = _tile(inf["x"] + vx * 1.85, inf["y"] + vy * 1.85)
            if (tx, ty) in belt_at:
                drops[(tx, ty)].append(i)

    def downstream(t):
        seen, q = {t}, deque([t])
        while q:
            c = q.popleft()
            for n in succ.get(c, ()):
                if n not in seen:
                    seen.add(n)
                    q.append(n)
        return seen

    def upstream(t):
        seen, q = {t}, deque([t])
        while q:
            c = q.popleft()
            for n in pred.get(c, ()):
                if n not in seen:
                    seen.add(n)
                    q.append(n)
        return seen

    net_in = set((analysis.theoretical_input_per_min or {}) if analysis else ())
    net_out = set((analysis.theoretical_output_per_min or {}) if analysis else ())
    hint = next((v for k, v in ORE_HINTS.items() if k in text.lower()), None)

    def machine_inputs(m):
        inf = info[m]
        if inf["recipe"] and inf["recipe"] in gd.recipes:
            return set(_ingredients(gd.recipes[inf["recipe"]]))
        if inf["type"] == "furnace":
            return {hint or "UNKNOWN_ORE"}
        if inf["type"] in ("boiler", "burner-generator"):
            return {"coal"}
        if inf["type"] == "lab":
            return {"SCIENCE_PACKS"}
        return set()

    def machine_outputs(m):
        inf = info[m]
        if inf["recipe"] and inf["recipe"] in gd.recipes:
            return set(_results(gd.recipes[inf["recipe"]]))
        if inf["type"] == "furnace":
            return {"PLATES"}
        if inf["type"] == "mining-drill":
            return {"ORE"}
        return set()

    def side_empty(t, d, sign):
        vx, vy = VEC.get(d, (0, 1))
        return (t[0] + sign * vx, t[1] + sign * vy) not in occupied

    inputs, outputs = [], []
    starts = [t for t in belt_at if not pred.get(t) and not drops.get(t)]
    for t in sorted(starts):
        inf = info[belt_at[t]]
        if inf["type"] == "underground-belt" and inf["ug"] == "output":
            continue
        chain = downstream(t)
        consumers = {m for c in chain for m in picks.get(c, ())}
        producers = {m for c in chain for m in drops.get(c, ())}
        wanted = set().union(*[machine_inputs(m) for m in consumers]) if consumers else set()
        made = set().union(*[machine_outputs(m) for m in producers]) if producers else set()
        items = sorted(i for i in wanted - made if not net_in or i in net_in or i.isupper())
        if not consumers:
            continue    # a belt nobody takes from is a pass-through, not an input
        used = set().union(*[drop_lane.get(c, set()) for c in chain]) if producers else set()
        lanes = sorted({1, 2} - used) or [1, 2]
        inputs.append({"tile": list(t), "dir": inf["dir"], "belt": inf["name"], "items": items,
                       "consumers": len(consumers), "chain_tiles": len(chain), "lanes": lanes})
    ends = [t for t in belt_at if not succ.get(t) or succ.get(t) == {t}] if belt_at else []
    for t in sorted(ends):
        inf = info[belt_at[t]]
        if inf["type"] == "underground-belt" and inf["ug"] == "input":
            continue
        chain = upstream(t)
        producers = {m for c in chain for m in drops.get(c, ())}
        if not producers:
            continue    # nothing is put on this belt inside the blueprint
        made = set().union(*[machine_outputs(m) for m in producers])
        items = sorted(i for i in made if not net_out or i in net_out or i.isupper())
        outputs.append({"tile": list(t), "dir": inf["dir"], "belt": inf["name"], "items": items,
                        "producers": len(producers), "chain_tiles": len(chain)})
    out_tiles = {tuple(p["tile"]) for p in outputs}
    drains = sorted(list(t) for t in ends if t not in out_tiles
                    and not (info[belt_at[t]]["type"] == "underground-belt" and info[belt_at[t]]["ug"] == "input"))
    # chest ports: containers only filled (output buffer) or only emptied (input buffer) by inserters
    fills, takes = defaultdict(list), defaultdict(list)
    for i, inf in enumerate(info):
        if inf["type"] != "inserter":
            continue
        reach = 2 if "long-handed" in inf["name"] else 1
        vx, vy = VEC.get(inf["dir"], (0, -1))
        tx, ty = _tile(inf["x"], inf["y"])
        src = occupied.get((tx + vx * reach, ty + vy * reach))
        dst = occupied.get((tx - vx * reach, ty - vy * reach))
        if dst is not None and info[dst]["type"] in ("container", "logistic-container"):
            fills[dst].append(src)
        if src is not None and info[src]["type"] in ("container", "logistic-container"):
            takes[src].append(dst)
    chest_in, chest_out = [], []
    for c in set(fills) | set(takes):
        pos = [info[c]["x"], info[c]["y"]]
        if takes.get(c) and not fills.get(c):
            items = sorted(set().union(*[machine_inputs(m) for m in takes[c] if m is not None]) &
                           (net_in or set().union(*[machine_inputs(m) for m in takes[c] if m is not None])))
            chest_in.append({"pos": pos, "entity": info[c]["name"], "items": items})
        elif fills.get(c) and not takes.get(c):
            items = sorted(set().union(*[machine_outputs(m) for m in fills[c] if m is not None]))
            chest_out.append({"pos": pos, "entity": info[c]["name"], "items": items})
    # fluid ports: pipe ends (pipe with <= 1 neighbouring fluid entity, or an unpaired pipe-to-ground)
    fluid_types = {"pipe", "pipe-to-ground", "pump", "storage-tank"}
    fluids_in = sorted(i for i in net_in if i in gd.fluids)
    fluids_out = sorted(i for i in net_out if i in gd.fluids)
    fluid_ports = []
    for i, inf in enumerate(info):
        if inf["type"] != "pipe":
            continue
        t = inf["tiles"][0]
        nb = sum(1 for dx, dy in VEC.values() if occupied.get((t[0] + dx, t[1] + dy)) is not None
                 and info[occupied[(t[0] + dx, t[1] + dy)]]["type"] in fluid_types | {"assembling-machine", "furnace",
                                                                                      "boiler", "generator", "mining-drill",
                                                                                      "offshore-pump"})
        if nb <= 1:
            fluid_ports.append({"tile": list(t)})
    notes = []
    if fluids_in or fluids_out:
        notes.append("fluid ports listed with candidate fluids only (which fluid per pipe is not resolved)")
    if any("UNKNOWN_ORE" in p["items"] for p in inputs):
        notes.append("furnace input ore not determinable from the blueprint")
    return {"inputs": inputs, "outputs": outputs, "chest_inputs": chest_in, "chest_outputs": chest_out,
            "fluid_ports": fluid_ports, "fluids_in": fluids_in, "fluids_out": fluids_out,
            "drains": drains, "belt_tiles": len(belt_at), "notes": notes}
