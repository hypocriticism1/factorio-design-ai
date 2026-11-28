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
        add(BELT, -2, 1, E)
        add(BELT, -1, 1, E)
        inputs += [{"name": "in1a", "item": in1[0], "x": -3, "y": 1, "dir": E},
                   {"name": "in1b", "item": in1[1], "x": -1, "y": 2, "dir": N}]
        forbidden += [(-2, 0), (-3, 0)]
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


GRAPHS = {"mid": {"military-science-pack": military("mid")}}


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
