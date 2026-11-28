"""Production blocks the random-map planner (and the in-game mod) can place.

A block is a fixed layout in local tile coordinates (x right, y down, (0, 0) = top-left tile of its
footprint) plus the belt ports the planner must connect plate belts to:

  inputs:    [{"ore": "iron-ore", "x": -1, "y": 0, "dir": E}]  the last tile of the routed plate belt
             and its direction (the tile it points into is the block's own input belt)
  forbidden: tiles no routed belt may occupy (ends of block belts, side-load stubs)
  mining:    {"iron-ore": (drill_pairs, furnaces)}  sized from the block's plate demand
             (electric mining drill 0.5 ore/s, electric furnace 0.625 plate/s)

Inserter convention: direction = side the inserter picks up from (NORTH picks from y-1, drops y+1).
An inserter drops on the far lane of a belt; a belt entering another belt from the side puts
everything on that side's lane (side-loading) when the target belt has a belt behind it.

Blocks (assembling machine 2, fast inserters, theoretical rates):
  electronic-circuit       180/min  (SimpleCircuitGenerator v0.2 + 3-chest sink)
  automation-science-pack   90/min  2 gear machines, 10 science machines on a copper|gear belt
  logistic-science-pack     45/min  gear, belt, inserter, circuit, cable machines -> belt|inserter
                                    belt -> 6 science machines
"""
from __future__ import annotations

import math

from .simple_generator import SimpleCircuitGenerator

N, E, S, W = 0, 4, 8, 12
AM, FI, BELT, POLE, CHEST = "assembling-machine-2", "fast-inserter", "transport-belt", "medium-electric-pole", "iron-chest"


def _circuit() -> dict:
    """SimpleCircuitGenerator v0.2 layout, shifted down one row, with circuits leaving on their own belt
    (y=0) through long-handed inserters. v0.4a/b showed that in the old layout (circuits dropped onto
    the iron belt, one sink at its end) iron plates leaked into the output chests: 545 plates in 10 min
    on an early-game map, which held circuits to 75/min."""
    ents = []
    for e in SimpleCircuitGenerator().build(1)["blueprint"]["entities"]:
        x, y, d = e["position"]["x"], e["position"]["y"] + 1, e.get("direction", 0)
        name = e["name"]
        if name == FI and y == 2.5 and d == S:            # old output inserter -> long-handed to y=0
            name, d = "long-handed-inserter", S
        ents.append({"name": name, "x": x, "y": y, "dir": d, "recipe": e.get("recipe")})
    occupied = {(math.floor(e["x"]), math.floor(e["y"])) for e in ents}
    for x in (2, 6):                                      # second long-handed per circuit machine
        if (x, 2) not in occupied:
            ents.append({"name": "long-handed-inserter", "x": x + 0.5, "y": 2.5, "dir": S, "recipe": None})
    for x in range(0, 15):                                # circuit belt to the sink
        ents.append({"name": BELT, "x": x + 0.5, "y": 0.5, "dir": E})
    for x in (10, 12, 14):
        ents.append({"name": FI, "x": x + 0.5, "y": 1.5, "dir": N})
        ents.append({"name": CHEST, "x": x + 0.5, "y": 2.5, "dir": 0})
    ents.append({"name": POLE, "x": 11.5, "y": 1.5, "dir": 0})
    return {"product": "electronic-circuit", "tier": "mid", "rate_per_min": 180, "w": 15, "h": 12, "entities": ents,
            "inputs": [{"ore": "iron-ore", "x": -1, "y": 1, "dir": E},
                       {"ore": "copper-ore", "x": -1, "y": 11, "dir": E}],
            "forbidden": [(15, 0), (9, 1), (9, 11), (-1, 0)],
            "mining": {"iron-ore": (3, 5), "copper-ore": (5, 8)},
            "needs": {"iron-plate": 3.0, "copper-plate": 4.5}}


AM1, YI, SPOLE, LI = "assembling-machine-1", "inserter", "small-electric-pole", "long-handed-inserter"
TIERS = {"mid": {"am": AM, "ins": FI, "pole": POLE}, "early": {"am": AM1, "ins": YI, "pole": SPOLE}}


class _B:
    def __init__(self, tier="mid"):
        self.ents = []
        self.t = TIERS[tier]

    def add(self, name, x, y, dir=0, recipe=None):
        """x, y = top-left tile; AMs are 3x3. Generic names (AM, FI, POLE) map to the tier's entities."""
        name = {AM: self.t["am"], FI: self.t["ins"], POLE: self.t["pole"]}.get(name, name)
        size = 3 if name in (AM, AM1) else 1
        self.ents.append({"name": name, "x": x + size / 2, "y": y + size / 2, "dir": dir, "recipe": recipe})

    def belt(self, x0, x1, y, dir=E):
        for x in range(x0, x1 + 1):
            self.add(BELT, x, y, dir)


def _red(tier="mid") -> dict:
    """y=0 iron belt -> 2 gear machines -> gears dropped on the south lane of the y=6 belt;
    copper side-loads onto its north lane at (0,6); 10 science machines below; output to chests.
    early: 2 iron inserters per gear machine (a yellow inserter moves ~0.83 items/s)."""
    b = _B(tier)
    b.belt(0, 4 if tier == "mid" else 5, 0)              # iron in (from (-1,0))
    for gx in (0, 3):
        if tier == "mid":
            b.add(FI, gx + 1, 1, N)                      # iron -> gear machine
        else:
            b.add(FI, gx, 1, N)
            b.add(FI, gx + 2, 1, N)
        b.add(AM, gx, 2, recipe="iron-gear-wheel")
        b.add(FI, gx + 1, 5, N)                          # gears -> belt (far = south lane)
    b.add(BELT, -1, 6, E)                                # stub so copper side-loads
    b.belt(0, 29, 6)
    for k in range(10):
        x = 3 * k
        b.add(FI, x + 1, 7, N)                           # copper + gears -> science
        b.add(AM, x, 8, recipe="automation-science-pack")
        b.add(FI, x + 1, 11, N)                          # science -> chest
        b.add(CHEST, x + 1, 12)
    if tier == "mid":
        for p in [(2, 1), (2, 5)] + [(x, 7) for x in (9, 15, 21, 27)] + [(x, 11) for x in (3, 9, 15, 21, 27)]:
            b.add(POLE, *p)
    blk = {"product": "automation-science-pack", "tier": tier, "rate_per_min": 90 if tier == "mid" else 60,
           "w": 30, "h": 13, "entities": b.ents,
           "inputs": [{"ore": "iron-ore", "x": -1, "y": 0, "dir": E},
                      {"ore": "copper-ore", "x": 0, "y": 5, "dir": S}],
           "forbidden": [(5 if tier == "mid" else 6, 0), (30, 6), (-2, 6), (-1, 7)],
           "mining": {"iron-ore": (3, 5), "copper-ore": (2, 3)},
           "needs": {"iron-plate": 3.0, "copper-plate": 1.5} if tier == "mid" else {"iron-plate": 2.0, "copper-plate": 1.0}}
    return _autopole(blk) if tier == "early" else blk


def _green(tier="mid") -> dict:
    """Top row fed by the iron belt (y=0): gear1 -> belt machine, gear2 + circuit -> inserter machine,
    cable machine (copper from the east) -> circuit machine. Transport belts reach the product belt
    (y=6) by a short vertical belt that side-loads them onto its north lane; inserters are dropped
    onto its south lane. 6 science machines below, output to chests.
    early: two iron inserters for gear2 and two copper inserters for the cable machine."""
    b = _B(tier)
    b.belt(0, 19, 0)                                     # iron in (from (-1,0))
    b.belt(21, 23, 0, W)                                 # copper in (from (24,0)), flows west
    top = [(0, "iron-gear-wheel"), (4, "transport-belt"), (9, "iron-gear-wheel"), (13, "inserter"),
           (17, "electronic-circuit"), (21, "copper-cable")]
    for x, r in top:
        if tier == "early" and x in (9, 21):
            b.add(FI, x, 1, N)
            b.add(FI, x + 2, 1, N)
        else:
            b.add(FI, x + 1, 1, N)                       # plate from the y=0 belt
        b.add(AM, x, 2, recipe=r)
    b.add(FI, 3, 3, W)                                   # gear1 -> belt machine
    b.add(FI, 7, 3, W)                                   # belt machine -> vertical belt (8,3)
    for y in (3, 4, 5):
        b.add(BELT, 8, y, S)
    b.add(FI, 12, 3, W)                                  # gear2 -> inserter machine
    b.add(FI, 16, 3, E)                                  # circuit machine -> inserter machine
    b.add(FI, 20, 2, E)                                  # cable machine -> circuit machine (x2)
    b.add(FI, 20, 4, E)
    b.add(FI, 14, 5, N)                                  # inserters -> product belt (south lane)
    b.add(BELT, 7, 6, E)                                 # stub: (8,5) side-loads belts onto the north lane
    b.belt(8, 30, 6)
    for k in range(6):
        x = 13 + 3 * k
        b.add(FI, x + 1, 7, N)
        b.add(AM, x, 8, recipe="logistic-science-pack")
        b.add(FI, x + 1, 11, N)
        b.add(CHEST, x + 1, 12)
    if tier == "mid":
        for p in [(4, 1), (13, 1), (20, 1), (13, 5)] + [(x, 7) for x in (16, 22, 28)] + [(x, 11) for x in (16, 22, 28)]:
            b.add(POLE, *p)
    blk = {"product": "logistic-science-pack", "tier": tier, "rate_per_min": 45 if tier == "mid" else 30,
           "w": 31, "h": 13, "entities": b.ents,
           "inputs": [{"ore": "iron-ore", "x": -1, "y": 0, "dir": E},
                      {"ore": "copper-ore", "x": 24, "y": 0, "dir": W}],
           "forbidden": [(20, 0), (31, 6), (6, 6), (7, 7), (8, 2)],
           "mining": {"iron-ore": (5, 7), "copper-ore": (2, 3)},
           "needs": {"iron-plate": 4.125, "copper-plate": 1.125} if tier == "mid" else {"iron-plate": 2.75, "copper-plate": 0.75}}
    return _autopole(blk) if tier == "early" else blk


def _circuit_early() -> dict:
    """The circuit block with assembling machine 1 and yellow inserters. Three yellow inserters move
    ~2.5 cables/s into each circuit machine, so each makes ~0.7 circuits/s (measured 93.8-100/min in v0.3f)."""
    blk = _circuit()
    names = {AM: AM1, FI: YI}
    blk["entities"] = [dict(e, name=names.get(e["name"], e["name"])) for e in blk["entities"] if e["name"] != POLE]
    blk.update(tier="early", rate_per_min=90, needs={"iron-plate": 1.67, "copper-plate": 2.5})
    return _autopole(blk)


_SUPPLY = {POLE: 3.5, SPOLE: 2.5, "substation": 9}
_REACH = {POLE: 9, SPOLE: 7.5, "substation": 18}
_POWERED = {AM, AM1, FI, YI, LI, "oil-refinery", "chemical-plant"}


def _covers(p, e, r):
    w, h = _SIZE.get(e["name"], (1, 1))
    bx0, bx1 = e["x"] - w / 2 + 0.15, e["x"] + w / 2 - 0.15
    by0, by1 = e["y"] - h / 2 + 0.15, e["y"] + h / 2 - 0.15
    return p[0] - r < bx1 and bx0 < p[0] + r and p[1] - r < by1 and by0 < p[1] + r


def _autopole(blk: dict, pole: str = SPOLE) -> dict:
    """Greedy pole placement inside the footprint: cover every powered entity, then join networks."""
    r, reach = _SUPPLY[pole], _REACH[pole]
    occ = set()
    for e in blk["entities"]:
        occ.update(_tiles(e))
    banned = occ | {tuple(t) for t in blk["forbidden"]} | {(p["x"], p["y"]) for p in blk["inputs"]}
    free = [(x + 0.5, y + 0.5) for y in range(blk["h"]) for x in range(blk["w"]) if (x, y) not in banned]
    powered = [e for e in blk["entities"] if e["name"] in _POWERED]
    todo = set(range(len(powered)))
    poles = []
    while todo:
        best = max(free, key=lambda p: (sum(1 for i in todo if _covers(p, powered[i], r)), -p[1], -p[0]))
        got = {i for i in todo if _covers(best, powered[i], r)}
        if not got:
            raise ValueError(f"{blk['product']}: cannot power {[powered[i]['name'] for i in todo]}")
        todo -= got
        poles.append(best)
        free.remove(best)

    def comps(ps):
        parent = list(range(len(ps)))

        def f(i):
            while parent[i] != i:
                i = parent[i]
            return i
        for i in range(len(ps)):
            for j in range(i + 1, len(ps)):
                if math.dist(ps[i], ps[j]) <= reach:
                    parent[f(i)] = f(j)
        return len({f(i) for i in range(len(ps))})
    while comps(poles) > 1:
        best = min(free, key=lambda p: (comps(poles + [p]), p[1], p[0]))
        if comps(poles + [best]) >= comps(poles):
            raise ValueError(f"{blk['product']}: cannot connect poles")
        poles.append(best)
        free.remove(best)
    for p in poles:
        blk["entities"].append({"name": pole, "x": p[0], "y": p[1], "dir": 0, "recipe": None})
    return blk




# ---------------------------------------------------------------------------------------------- checks
_SIZE = {AM: (3, 3), "assembling-machine-1": (3, 3), FI: (1, 1), "inserter": (1, 1), BELT: (1, 1), POLE: (1, 1),
         "small-electric-pole": (1, 1), CHEST: (1, 1), LI: (1, 1), "underground-belt": (1, 1), "pipe": (1, 1),
         "pipe-to-ground": (1, 1), "oil-refinery": (5, 5), "chemical-plant": (3, 3)}
_STEP = {N: (0, -1), E: (1, 0), S: (0, 1), W: (-1, 0)}


def _tiles(e):
    w, h = _SIZE[e["name"]]
    x0, y0 = round(e["x"] - w / 2), round(e["y"] - h / 2)
    return [(x0 + i, y0 + j) for i in range(w) for j in range(h)]


def check(block: dict) -> list[str]:
    """Static sanity checks: overlaps, inserter pick/drop targets, power coverage, pole wiring."""
    errs = []
    occ = {}
    for i, e in enumerate(block["entities"]):
        for t in _tiles(e):
            if t in occ:
                errs.append(f"overlap at {t}: {e['name']} / {block['entities'][occ[t]]['name']}")
            occ[t] = i
    ents = block["entities"]
    for e in ents:
        if e["name"] not in (FI, YI, LI):
            continue
        dx, dy = _STEP[e["dir"]]
        r = 2 if e["name"] == LI else 1
        tx, ty = math.floor(e["x"]), math.floor(e["y"])
        src, dst = occ.get((tx + dx * r, ty + dy * r)), occ.get((tx - dx * r, ty - dy * r))
        if src is None or dst is None:
            errs.append(f"inserter at ({tx},{ty}) has no {'source' if src is None else 'target'}")
            continue
        s, d = ents[src], ents[dst]
        if d["name"] in (AM, AM1) and s["name"] in (AM, AM1) and s["recipe"] == d["recipe"]:
            errs.append(f"inserter at ({tx},{ty}) moves between two {s['recipe']} machines")
        if s["name"] in (CHEST,) or d["name"] in (POLE, SPOLE):
            errs.append(f"inserter at ({tx},{ty}) goes the wrong way ({s['name']} -> {d['name']})")
    poles = [e for e in ents if e["name"] in (POLE, SPOLE)]
    for e in ents:
        if e["name"] not in _POWERED:
            continue
        w, h = _SIZE[e["name"]]
        bx0, bx1 = e["x"] - w / 2 + 0.15, e["x"] + w / 2 - 0.15
        by0, by1 = e["y"] - h / 2 + 0.15, e["y"] + h / 2 - 0.15
        if not any(_covers((p["x"], p["y"]), e, _SUPPLY[p["name"]]) for p in poles):
            errs.append(f"unpowered {e['name']} at ({e['x']},{e['y']})")
    if poles:
        seen, todo = {0}, [0]
        while todo:
            a = poles[todo.pop()]
            for j, b in enumerate(poles):
                if j not in seen and math.hypot(a["x"] - b["x"], a["y"] - b["y"]) <= min(_REACH[a["name"]], _REACH[b["name"]]):
                    seen.add(j)
                    todo.append(j)
        if len(seen) != len(poles):
            errs.append(f"poles not all connected ({len(seen)}/{len(poles)})")
    for p in block["inputs"]:
        if (p["x"], p["y"]) in occ:
            errs.append(f"input port {p} is occupied")
        if p.get("fluid"):
            fl = block.get("fluids", {})
            if not any(fl.get(f"{p['x'] + a},{p['y'] + b}") == p["item"] for a, b in ((1, 0), (-1, 0), (0, 1), (0, -1))):
                errs.append(f"fluid port {p['name']} is not next to a {p['item']} pipe")
            continue
        dx, dy = _STEP[p["dir"]]
        nxt = occ.get((p["x"] + dx, p["y"] + dy))
        if nxt is None or ents[nxt]["name"] != BELT:
            errs.append(f"input port {p} does not point into a block belt")
    if block.get("output"):
        o = block["output"]
        if (o["x"], o["y"]) in occ:
            errs.append(f"output port {o} is occupied")
        dx, dy = _STEP[o["dir"]]
        prv = occ.get((o["x"] - dx, o["y"] - dy))
        if prv is None or ents[prv]["name"] != BELT or ents[prv]["dir"] != o["dir"]:
            errs.append(f"output port {o} is not fed by a block belt")
    for t in block["forbidden"]:
        if tuple(t) in occ:
            errs.append(f"forbidden tile {t} is occupied")
    return errs


BLOCKS = {b["product"]: b for b in (_circuit(), _red(), _green())}            # mid tier (verified v0.2 set)
EARLY = {b["product"]: b for b in (_circuit_early(), _red("early"), _green("early"))}


def to_lua() -> str:
    def v(x):
        if isinstance(x, float) and x.is_integer():
            return str(x)
        return repr(x)
    out = ["-- Generated from factorio_design.adapters.blocks (do not edit by hand).",
           "-- BLOCKS[tier][product]; positions are local: (0,0) is the footprint's top-left tile,",
           "-- x, y are entity centres. needs = plates per second at the nominal rate.",
           "return {"]
    for tier, table in (("mid", BLOCKS), ("early", EARLY)):
        out.append(f'  {tier} = {{')
        for key, b in table.items():
            out.append(f'    ["{key}"] = {{')
            out.append(f'      product = "{b["product"]}", tier = "{tier}", rate_per_min = {b["rate_per_min"]}, '
                       f'w = {b["w"]}, h = {b["h"]},')
            out.append("      mining = {" + ", ".join(f'["{o}"] = {{{p}, {f}}}' for o, (p, f) in b["mining"].items()) + "},")
            out.append("      needs = {" + ", ".join(f'["{k}"] = {v(x)}' for k, x in b["needs"].items()) + "},")
            out.append("      inputs = {" + ", ".join(f'{{ore = "{p["ore"]}", x = {p["x"]}, y = {p["y"]}, dir = {p["dir"]}}}'
                                                    for p in b["inputs"]) + "},")
            out.append("      forbidden = {" + ", ".join(f"{{{x}, {y}}}" for x, y in b["forbidden"]) + "},")
            out.append("      entities = {")
            for e in b["entities"]:
                r = f', recipe = "{e["recipe"]}"' if e.get("recipe") else ""
                out.append(f'        {{name = "{e["name"]}", x = {v(e["x"])}, y = {v(e["y"])}, dir = {e["dir"]}{r}}},')
            out.append("      },")
            out.append("    },")
        out.append("  },")
    out.append("}")
    return "\n".join(out) + "\n"
