"""Factories made of several blocks joined by belts (v0.4).

A graph has block nodes (a row of assemblers), smelter nodes (furnaces fed by a plate belt) and
edges. An edge brings one item to one input port: from another node's output, or from a raw source
the planner creates on the spot (an ore column for plates/bricks, a coal column for coal).

Row block, local coordinates (x right, y down, (0,0) = footprint top-left), n assemblers side by side:
  y=0  output belt flowing east, leaves at (W, 0)   [or chests, for the final block]
  y=1  input belt 1 flowing east (port (-1, 1)); with two items: item a enters at (-3, 1),
       item b side-loads from the south at (-1, 2) onto the belt's other lane
  y=2  per assembler: inserter (in 1), long-handed inserter (product -> y=0, reaching over y=1), pole
  y=3..5 assemblers
  y=6  inserter (in 2), y=7 input belt 2 (port (-1, 7))
Every input belt carries only what that block takes, and every product has its own belt, so lanes
never mix except where a side-load puts the second item on the free lane.
"""
from __future__ import annotations

import math

from .blocks import AM, AM1, BELT, CHEST, FI, LI, POLE, YI, E, N, S, W, _autopole, check  # noqa: F401

SPEED = {AM: 0.75, AM1: 0.5}


def row_block(recipe: str, n: int, in1: list[str], in2: str | None = None, final: bool = False,
              tier: str = "mid") -> dict:
    am, ins = (AM, FI) if tier == "mid" else (AM1, YI)
    W_ = 3 * n
    ents = []

    def add(name, x, y, d=0, recipe=None):
        size = 3 if name in (AM, AM1) else 1
        ents.append({"name": name, "x": x + size / 2, "y": y + size / 2, "dir": d, "recipe": recipe})

    for k in range(n):
        x0 = 3 * k
        add(ins, x0, 2, N)                        # input 1 -> assembler
        add(LI, x0 + 1, 2, S)                     # assembler -> y=0 (belt or chest)
        add(am, x0, 3, recipe=recipe)
        if in2:
            add(ins, x0 + 1, 6, S)                # input 2 (y=7) -> assembler
        if final:
            add(CHEST, x0 + 1, 0)
    if not final:
        for x in range(W_):
            add(BELT, x, 0, E)
    for x in range(W_):
        add(BELT, x, 1, E)
    if in2:
        for x in range(W_):
            add(BELT, x, 7, E)
    inputs, forbidden = [], [(W_, 1), (-1, 0)]
    if len(in1) == 2:
        # both inputs side-load, each onto its own lane: in1a from the north (left lane), in1b from
        # the south (right lane). A belt fed straight in can fill both lanes (ore from a mining
        # column does) and would block the other input (v0.7d: stone filled the rail block's belt,
        # steel could not get on). The stub at x=-3 keeps x=-2 straight, so it side-loads.
        add(BELT, -3, 1, E)
        add(BELT, -2, 1, E)
        add(BELT, -1, 1, E)
        inputs += [{"name": "in1a", "item": in1[0], "x": -2, "y": 0, "dir": S},
                   {"name": "in1b", "item": in1[1], "x": -1, "y": 2, "dir": N}]
        forbidden += [(-3, 0), (-4, 1)]
    else:
        inputs.append({"name": "in1", "item": in1[0], "x": -1, "y": 1, "dir": E})
    if in2:
        inputs.append({"name": "in2", "item": in2, "x": -1, "y": 7, "dir": E})
        forbidden.append((W_, 7))
    blk = {"product": recipe, "tier": tier, "w": W_, "h": 8 if in2 else 6, "entities": ents,
           "inputs": inputs, "forbidden": forbidden, "machines": n,
           "output": None if final else {"x": W_, "y": 0, "dir": E}}
    blk = _autopole(blk, POLE if tier == "mid" else "small-electric-pole")
    # inputs need "ore" keys for the generic checker
    for p in blk["inputs"]:
        p["ore"] = p["item"]
    return blk


# fluid connection points (Factorio 2.x data.raw, entity facing north): position relative to the
# centre, connection direction. Rotated with the entity.
FLUID_CONN = {
    "oil-refinery": [((-1, 2), S), ((1, 2), S), ((-2, -2), N), ((0, -2), N), ((2, -2), N)],
    "chemical-plant": [((-1, -1), N), ((1, -1), N), ((-1, 1), S), ((1, 1), S)],
}


def _rot(p, d):
    x, y = p
    return {N: (x, y), E: (-y, x), S: (-x, -y), W: (y, -x)}[d]


def conn_tiles(name, cx, cy, d):
    """target tiles (where a pipe connects) of every fluid box, in fluid_boxes order"""
    out = []
    for (px, py), cd in FLUID_CONN[name]:
        rx, ry = _rot((px, py), d)
        dd = (cd + d) % 16
        st = {N: (0, -1), E: (1, 0), S: (0, 1), W: (-1, 0)}[dd]
        out.append((math.floor(cx + rx) + st[0], math.floor(cy + ry) + st[1]))
    return out


def oil_block(final: bool = False) -> dict:
    """Basic oil processing: crude oil (pipe port) -> 2 oil refineries -> petroleum gas -> a plastic
    chemical plant (+ coal on a belt) and a sulfur chemical plant (+ water, pipe port).
    Refineries face north (crude in at their bottom-right box, petroleum out at top-left), chemical plants
    face south (inputs at their bottom). Every pipe network touches only its own fluid's connections.
    Products leave through long-handed inserters: plastic west, sulfur east (or into chests)."""
    ents, fl = [], {}

    def add(name, x, y, d=0, recipe=None):
        ents.append({"name": name, "x": x, "y": y, "dir": d, "recipe": recipe})

    def pipe(x, y, fluid):
        add("pipe", x + 0.5, y + 0.5)
        fl[(x, y)] = fluid

    # pre-shift coordinates; shifted by (+1, +5) at the end so the footprint starts at (0, 0)
    add("oil-refinery", 2.5, 7.5, N, "basic-oil-processing")
    add("oil-refinery", 8.5, 7.5, N, "basic-oil-processing")
    add("chemical-plant", 2.5, -0.5, S, "plastic-bar")
    add("chemical-plant", 8.5, -0.5, S, "sulfur")
    r1, r2 = conn_tiles("oil-refinery", 2.5, 7.5, N), conn_tiles("oil-refinery", 8.5, 7.5, N)
    pl, su = conn_tiles("chemical-plant", 2.5, -0.5, S), conn_tiles("chemical-plant", 8.5, -0.5, S)
    assert r1[1] == (3, 10) and r2[1] == (9, 10) and r1[2] == (0, 4) and r2[2] == (6, 4), (r1, r2)
    assert set(pl[:2]) == {(1, 1), (3, 1)} and su[0] == (9, 1) and su[1] == (7, 1), (pl, su)
    for t in [(3, 10), (3, 11), (9, 10)] + [(x, 11) for x in range(4, 11)]:
        pipe(*t, "crude-oil")
    # petroleum: every refinery output is joined (v0.6b: with only the top-left output piped the
    # refineries stopped at "output full" - basic oil processing does not use that box)
    for t in [(0, 4), (2, 4), (4, 4), (6, 4), (8, 4), (10, 4), (2, 2), (1, 1), (2, 1), (3, 1), (7, 2), (7, 1)] \
            + [(x, 3) for x in range(0, 11)]:
        pipe(*t, "petroleum-gas")
    for t in [(9, 1), (10, 1)]:
        pipe(*t, "water")
    # items
    add(FI, 2.5, -2.5, N)                       # coal (y=-4) -> plastic plant
    add(LI, 1.5, -2.5, S)                       # plastic -> y=-5
    add(LI, 3.5, -2.5, S)
    add(LI, 8.5, -2.5, S)                       # sulfur -> y=-5
    for x in range(0, 4):
        add(BELT, x + 0.5, -3.5, E)             # coal belt
    if final:
        for x in (1, 3, 8):
            add(CHEST, x + 0.5, -4.5)
    else:
        for x in range(0, 4):
            add(BELT, x + 0.5, -4.5, W)         # plastic leaves west
        for x in range(7, 11):
            add(BELT, x + 0.5, -4.5, E)         # sulfur leaves east
    # every fluid-box target that is not used is marked so routed pipes keep away from it
    blocked_conn = [t for t in r1 + r2 + pl + su if t not in fl]
    dx, dy = 1, 5
    for e in ents:
        e["x"] += dx
        e["y"] += dy
    inputs = [{"name": "coal", "item": "coal", "x": -1 + dx, "y": -4 + dy, "dir": E},
              # fluid ports: "dir" only says where the pipe comes from (east), so the approach stays reserved
              {"name": "crude", "item": "crude-oil", "x": 11 + dx, "y": 11 + dy, "dir": W, "fluid": True},
              {"name": "water", "item": "water", "x": 11 + dx, "y": 1 + dy, "dir": W, "fluid": True}]
    blk = {"product": "plastic-bar" if final else "oil", "tier": "mid", "w": 13, "h": 17, "entities": ents,
           "inputs": inputs, "forbidden": [(4 + dx, -4 + dy)], "machines": 4,
           "fluids": {f"{x + dx},{y + dy}": f for (x, y), f in fl.items()},
           "fluid_targets": [[x + dx, y + dy] for x, y in blocked_conn],
           "outputs": None if final else {"plastic-bar": {"x": -1 + dx, "y": -5 + dy, "dir": W},
                                          "sulfur": {"x": 11 + dx, "y": -5 + dy, "dir": E}},
           "output": None}
    blk = _autopole(blk, POLE)
    for p in blk["inputs"]:
        p["ore"] = p["item"]
    return blk


def oil_test() -> dict:
    """v0.6 step 1: the oil block alone, plastic and sulfur into chests (checks the fluid geometry)."""
    return {"product": "plastic-bar", "tier": "mid", "rate_per_min": 45, "nodes": {"final": oil_block(final=True)},
            "edges": [{"to": "final", "port": "coal", "from": "raw", "item": "coal", "rate": 0.375},
                      {"to": "final", "port": "crude", "from": "raw", "item": "crude-oil", "rate": 21},
                      {"to": "final", "port": "water", "from": "raw", "item": "water", "rate": 2}]}


def military(tier: str = "mid") -> dict:
    """Military science pack, 18/min (mid tier; measured 17.6 to 18.4 on 5 maps in v0.4d). Crafting times at assembling machine 2 (speed 0.75):
    military 13.3 s / 2 packs, piercing rounds 8 s, grenade 10.7 s, firearm magazine 1.3 s, wall 0.67 s."""
    nodes = {
        "final": row_block("military-science-pack", 2, ["grenade", "stone-wall"], "piercing-rounds-magazine",
                           final=True, tier=tier),
        "walls": row_block("stone-wall", 1, ["stone-brick"], tier=tier),
        "grenade": row_block("grenade", 3, ["iron-plate"], "coal", tier=tier),
        "piercing": row_block("piercing-rounds-magazine", 2, ["steel-plate", "copper-plate"], "firearm-magazine",
                              tier=tier),
        "firearm": row_block("firearm-magazine", 1, ["iron-plate"], tier=tier),
        "steel": {"smelter": True, "input": "iron-plate", "output": "steel-plate", "rate": 0.125},
    }
    # per second at 15/min (0.125 crafts/s): edges listed from the final block outwards
    edges = [
        {"to": "final", "port": "in1a", "from": "grenade"},
        {"to": "final", "port": "in1b", "from": "walls"},
        {"to": "final", "port": "in2", "from": "piercing"},
        {"to": "piercing", "port": "in1a", "from": "steel"},
        {"to": "piercing", "port": "in1b", "from": "raw", "item": "copper-plate", "rate": 0.625},
        {"to": "piercing", "port": "in2", "from": "firearm"},
        # grenades held the v0.4a/b runs to 12/min with 2 machines on a 1.25/s iron feed: 3 machines, 2/s
        {"to": "grenade", "port": "in1", "from": "raw", "item": "iron-plate", "rate": 2.0},
        {"to": "grenade", "port": "in2", "from": "raw", "item": "coal", "rate": 1.0},
        {"to": "walls", "port": "in1", "from": "raw", "item": "stone-brick", "rate": 1.25},
        {"to": "firearm", "port": "in1", "from": "raw", "item": "iron-plate", "rate": 0.5},
        {"to": "steel", "port": "in", "from": "raw", "item": "iron-plate", "rate": 0.625},
    ]
    return {"product": "military-science-pack", "tier": tier, "rate_per_min": 18, "nodes": nodes, "edges": edges}


def chemical(tier: str = "mid") -> dict:
    """Chemical science pack, 15/min (mid tier, assembling machine 2 at speed 0.75):
    final 4 machines (32 s / 2 packs), engines 4 (13.3 s), advanced circuits 4 (8 s), circuits 2,
    copper cable 2 + 2 (a long-handed inserter moves ~1.2 items/s, so cable needs two machines per
    block), gears 1, pipes 1, steel furnaces, and the oil block (plastic, sulfur)."""
    nodes = {
        "final": row_block("chemical-science-pack", 4, ["engine-unit", "advanced-circuit"], "sulfur",
                           final=True, tier=tier),
        "engines": row_block("engine-unit", 4, ["steel-plate", "pipe"], "iron-gear-wheel", tier=tier),
        "advanced": row_block("advanced-circuit", 4, ["electronic-circuit", "plastic-bar"], "copper-cable", tier=tier),
        "oil": oil_block(final=False),
        "circuits": row_block("electronic-circuit", 2, ["iron-plate"], "copper-cable", tier=tier),
        "cable_adv": row_block("copper-cable", 2, ["copper-plate"], tier=tier),
        "cable_circ": row_block("copper-cable", 3, ["copper-plate"], tier=tier),
        "gears": row_block("iron-gear-wheel", 1, ["iron-plate"], tier=tier),
        "pipes": row_block("pipe", 1, ["iron-plate"], tier=tier),
        "steel": {"smelter": True, "input": "iron-plate", "output": "steel-plate", "rate": 0.25},
    }
    edges = [
        {"to": "final", "port": "in1a", "from": "engines"},
        {"to": "final", "port": "in1b", "from": "advanced"},
        {"to": "final", "port": "in2", "from": "oil", "out": "sulfur"},
        {"to": "advanced", "port": "in1a", "from": "circuits"},
        {"to": "advanced", "port": "in1b", "from": "oil", "out": "plastic-bar"},
        {"to": "advanced", "port": "in2", "from": "cable_adv"},
        {"to": "engines", "port": "in1a", "from": "steel"},
        {"to": "engines", "port": "in1b", "from": "pipes"},
        {"to": "engines", "port": "in2", "from": "gears"},
        {"to": "circuits", "port": "in2", "from": "cable_circ"},
        {"to": "oil", "port": "crude", "from": "raw", "item": "crude-oil", "rate": 21},
        {"to": "oil", "port": "water", "from": "raw", "item": "water", "rate": 2},
        {"to": "oil", "port": "coal", "from": "raw", "item": "coal", "rate": 0.375},
        {"to": "circuits", "port": "in1", "from": "raw", "item": "iron-plate", "rate": 0.75},
        {"to": "cable_adv", "port": "in1", "from": "raw", "item": "copper-plate", "rate": 0.75},
        {"to": "cable_circ", "port": "in1", "from": "raw", "item": "copper-plate", "rate": 1.125},
        {"to": "gears", "port": "in1", "from": "raw", "item": "iron-plate", "rate": 0.5},
        {"to": "pipes", "port": "in1", "from": "raw", "item": "iron-plate", "rate": 0.5},
        {"to": "steel", "port": "in", "from": "raw", "item": "iron-plate", "rate": 1.25},
    ]
    return {"product": "chemical-science-pack", "tier": tier, "rate_per_min": 15, "nodes": nodes, "edges": edges}


def production(tier: str = "mid") -> dict:
    """Production science pack, 10/min (mid tier, assembling machine 2 at speed 0.75; Factorio 2:
    1 electric furnace + 1 productivity module + 30 rails -> 3 packs in 21 s).
    Per second at 10/min (0.0556 crafts/s): final 2 machines (28 s), electric furnace 1 (6.7 s),
    productivity module 2 (20 s), rails 2 (1.67/s; a long-handed inserter moves ~1.2/s), iron
    sticks 1, advanced circuits 5 (8 s, 0.556/s), circuits 2 (1.39/s), copper cable 4 + 3, steel
    furnaces (1.39/s), stone bricks, raw stone for the rails and the oil block for plastic (1.11/s).
    Circuits and advanced circuits feed two blocks each through a splitter hub; steel has two smelter
    columns (one iron column for all of it would need 18 drills on one patch)."""
    nodes = {
        "final": row_block("production-science-pack", 2, ["electric-furnace", "productivity-module"], "rail",
                           final=True, tier=tier),
        "efurnace": row_block("electric-furnace", 1, ["steel-plate", "stone-brick"], "advanced-circuit", tier=tier),
        "module": row_block("productivity-module", 2, ["advanced-circuit"], "electronic-circuit", tier=tier),
        "rails": row_block("rail", 2, ["stone", "steel-plate"], "iron-stick", tier=tier),
        "advanced": row_block("advanced-circuit", 5, ["electronic-circuit", "plastic-bar"], "copper-cable", tier=tier),
        "steel_f": {"smelter": True, "input": "iron-plate", "output": "steel-plate", "rate": 0.56},
        "steel_r": {"smelter": True, "input": "iron-plate", "output": "steel-plate", "rate": 0.83},
        "sticks": row_block("iron-stick", 1, ["iron-plate"], tier=tier),
        "circuits": row_block("electronic-circuit", 2, ["iron-plate"], "copper-cable", tier=tier),
        "oil": oil_block(final=False),
        "cable_adv": row_block("copper-cable", 3, ["copper-plate"], tier=tier),
        "cable_circ": row_block("copper-cable", 4, ["copper-plate"], tier=tier),
    }
    edges = [
        {"to": "final", "port": "in1a", "from": "efurnace"},
        {"to": "final", "port": "in1b", "from": "module"},
        {"to": "final", "port": "in2", "from": "rails"},
        {"to": "efurnace", "port": "in2", "from": "advanced"},
        {"to": "efurnace", "port": "in1a", "from": "steel_f"},
        {"to": "efurnace", "port": "in1b", "from": "raw", "item": "stone-brick", "rate": 0.56},
        {"to": "module", "port": "in1", "from": "advanced"},
        {"to": "module", "port": "in2", "from": "circuits"},
        {"to": "rails", "port": "in1b", "from": "steel_r"},
        {"to": "rails", "port": "in1a", "from": "raw", "item": "stone", "rate": 0.83},
        {"to": "rails", "port": "in2", "from": "sticks"},
        {"to": "advanced", "port": "in1a", "from": "circuits"},
        {"to": "advanced", "port": "in1b", "from": "oil", "out": "plastic-bar"},
        {"to": "advanced", "port": "in2", "from": "cable_adv"},
        {"to": "circuits", "port": "in2", "from": "cable_circ"},
        {"to": "oil", "port": "crude", "from": "raw", "item": "crude-oil", "rate": 25},
        {"to": "oil", "port": "water", "from": "raw", "item": "water", "rate": 2},
        {"to": "oil", "port": "coal", "from": "raw", "item": "coal", "rate": 0.56},
        {"to": "steel_f", "port": "in", "from": "raw", "item": "iron-plate", "rate": 2.8},
        {"to": "steel_r", "port": "in", "from": "raw", "item": "iron-plate", "rate": 4.15},
        {"to": "sticks", "port": "in1", "from": "raw", "item": "iron-plate", "rate": 0.42},
        {"to": "circuits", "port": "in1", "from": "raw", "item": "iron-plate", "rate": 1.39},
        {"to": "cable_adv", "port": "in1", "from": "raw", "item": "copper-plate", "rate": 1.39},
        {"to": "cable_circ", "port": "in1", "from": "raw", "item": "copper-plate", "rate": 2.08},
    ]
    return {"product": "production-science-pack", "tier": tier, "rate_per_min": 10, "nodes": nodes, "edges": edges}


GRAPHS = {"mid": {"military-science-pack": military("mid"), "plastic-bar": oil_test(),
                  "chemical-science-pack": chemical("mid"),
                  "production-science-pack": production("mid")}}


def to_lua() -> str:
    def v(x):
        if x is None:
            return "nil"
        if isinstance(x, bool):
            return "true" if x else "false"
        if isinstance(x, str):
            return f'"{x}"'
        if isinstance(x, float) and x.is_integer():
            return str(int(x)) if False else str(x)
        return repr(x)

    def table(d, ind):
        pad = "  " * ind
        if isinstance(d, dict):
            items = []
            for k, x in d.items():
                if x is None:
                    continue
                key = k if k.isidentifier() else f'["{k}"]'
                items.append(f"{pad}  {key} = {table(x, ind + 1)},")
            return "{\n" + "\n".join(items) + f"\n{pad}}}"
        if isinstance(d, (list, tuple)):
            if all(not isinstance(x, (dict, list, tuple)) for x in d):
                return "{" + ", ".join(v(x) for x in d) + "}"
            return "{\n" + "\n".join(f"{pad}  {table(x, ind + 1)}," for x in d) + f"\n{pad}}}"
        return v(d)
    return ("-- Generated from factorio_design.adapters.graph (do not edit by hand).\n"
            "-- GRAPHS[tier][product] = {nodes = {id = block | smelter}, edges = {...}}\n"
            "return " + table(GRAPHS, 0) + "\n")


if __name__ == "__main__":
    for tier, gs in GRAPHS.items():
        for prod, g in gs.items():
            for nid, nd in g["nodes"].items():
                if nd.get("smelter"):
                    continue
                print(tier, prod, nid, nd["w"], "x", nd["h"], check(nd) or "OK")
