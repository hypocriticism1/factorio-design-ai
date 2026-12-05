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
              tier: str = "mid", fluid: str | None = None, machine: str | None = None) -> dict:
    """fluid: a fluid ingredient (sulfuric acid, lubricant) comes on a pipe along y=6 under the
    machines instead of the in2 belt; the machines face south so their fluid input is at the
    bottom middle (assembling machine) or bottom corners (chemical plant)."""
    if fluid:
        return fluid_row_block(recipe, n, in1, fluid, final, machine or AM)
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
    if in2 and isinstance(in2, list) and len(in2) == 2:
        # two items on input belt 2: it runs west from the east side, so its side-loads (in2a from
        # the north, in2b from the south) are away from in1's ports on the west (v0.8b: their belts
        # crossed and walled each other in)
        ents[:] = [e for e in ents if not (e["name"] == BELT and e["y"] == 7.5)]
        for x in range(0, W_ + 6):
            add(BELT, x, 7, W)
        inputs += [{"name": "in2a", "item": in2[0], "x": W_ + 4, "y": 6, "dir": S},
                   {"name": "in2b", "item": in2[1], "x": W_ + 3, "y": 8, "dir": N}]
        forbidden += [(-1, 7), (W_ + 5, 6), (W_ + 6, 7), (W_ + 3, 6), (W_ + 4, 8), (W_ + 5, 8), (W_ + 2, 6), (W_ + 2, 8)]
    elif in2:
        inputs.append({"name": "in2", "item": in2 if isinstance(in2, str) else in2[0], "x": -1, "y": 7, "dir": E})
        forbidden.append((W_, 7))
    blk = {"product": recipe, "tier": tier, "w": W_, "h": 8 if in2 else 6, "entities": ents,
           "inputs": inputs, "forbidden": forbidden, "machines": n,
           "output": None if final else {"x": W_, "y": 0, "dir": E}}
    blk = _autopole(blk, POLE if tier == "mid" else "small-electric-pole")
    # inputs need "ore" keys for the generic checker
    for p in blk["inputs"]:
        p["ore"] = p["item"]
    return blk


def fluid_row_block(recipe: str, n: int, in1: list[str], fluid: str, final: bool, machine: str) -> dict:
    """Like row_block, with a fluid ingredient on a pipe at y=6 (port at (-1, 6), from the west)."""
    ents = []
    W_ = 3 * n

    def add(name, x, y, d=0, recipe=None):
        size = 3 if name in (AM, AM1, "chemical-plant") else 1
        ents.append({"name": name, "x": x + size / 2, "y": y + size / 2, "dir": d, "recipe": recipe})

    for k in range(n):
        x0 = 3 * k
        add(FI, x0, 2, N)
        add(LI, x0 + 1, 2, S)
        add(machine, x0, 3, S, recipe=recipe)
        if final:
            add(CHEST, x0 + 1, 0)
    if not final:
        for x in range(W_):
            add(BELT, x, 0, E)
    for x in range(W_):
        add(BELT, x, 1, E)
    chem = machine == "chemical-plant"
    if chem:
        # a chemical plant takes the fluid at its bottom-right box; the bottom-left one stays unpiped
        assert n == 1, "one chemical plant per fluid row"
        for x in (1, 2):
            add("pipe", x, 6)
    else:
        for x in range(W_):
            add("pipe", x, 6)
    inputs, forbidden = [], [(W_, 1), (-1, 0)] + ([(-1, 6), (W_, 5), (W_, 7)] if chem else [(W_, 6), (-1, 5), (-1, 7)])
    if len(in1) == 2:
        add(BELT, -3, 1, E)
        add(BELT, -2, 1, E)
        add(BELT, -1, 1, E)
        inputs += [{"name": "in1a", "item": in1[0], "x": -2, "y": 0, "dir": S},
                   {"name": "in1b", "item": in1[1], "x": -1, "y": 2, "dir": N}]
        forbidden += [(-3, 0), (-4, 1)]
    else:
        inputs.append({"name": "in1", "item": in1[0], "x": -1, "y": 1, "dir": E})
    if chem:
        inputs.append({"name": "fluid", "item": fluid, "x": W_, "y": 6, "dir": W, "fluid": True})
    else:
        inputs.append({"name": "fluid", "item": fluid, "x": -1, "y": 6, "dir": E, "fluid": True})
    # the machines' fluid outputs (top) are unused: keep routed pipes off those tiles
    targets = []
    for k in range(n):
        x0 = 3 * k
        if machine == "chemical-plant":
            targets += [[x0, 2], [x0 + 2, 2], [x0, 6]]
        else:
            targets += [[x0 + 1, 2]]
    blk = {"product": recipe, "tier": "mid", "w": W_, "h": 7, "entities": ents,
           "inputs": inputs, "forbidden": forbidden, "machines": n,
           "fluids": {f"{x},6": fluid for x in ((1, 2) if chem else range(W_))},
           "fluid_targets": targets,
           "output": None if final else {"x": W_, "y": 0, "dir": E}}
    blk = _autopole(blk, POLE)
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


# ---------------------------------------------------------------------------------------------
# fluid network check: which pipes, undergrounds and machine fluid boxes join, and is every joined
# network one fluid? (machine fluid boxes are given by recipe: ingredient/result order -> box order)
STEPD = {N: (0, -1), E: (1, 0), S: (0, 1), W: (-1, 0)}
FBOX = {   # entity facing north: (position, connection direction, "in"/"out")
    "oil-refinery": [((-1, 2), S, "in"), ((1, 2), S, "in"), ((-2, -2), N, "out"), ((0, -2), N, "out"), ((2, -2), N, "out")],
    "chemical-plant": [((-1, -1), N, "in"), ((1, -1), N, "in"), ((-1, 1), S, "out"), ((1, 1), S, "out")],
    AM: [((0, -1), N, "in"), ((0, 1), S, "out")],
}
RECIPE_FLUIDS = {   # recipe -> (fluid inputs in order, fluid outputs in order)
    "advanced-oil-processing": (["water", "crude-oil"], ["heavy-oil", "light-oil", "petroleum-gas"]),
    "basic-oil-processing": ([None, "crude-oil"], [None, None, "petroleum-gas"]),
    "heavy-oil-cracking": (["water", "heavy-oil"], ["light-oil"]),
    "light-oil-cracking": (["water", "light-oil"], ["petroleum-gas"]),
    "lubricant": (["heavy-oil"], ["lubricant"]),
    "sulfuric-acid": (["water"], ["sulfuric-acid"]),
    "sulfur": (["water", "petroleum-gas"], []),
    "plastic-bar": (["petroleum-gas"], []),
    "battery": (["sulfuric-acid"], []),
    "processing-unit": (["sulfuric-acid"], []),
    "electric-engine-unit": (["lubricant"], []),
}


def fluid_check(ents: list[dict], ports: dict | None = None) -> list[str]:
    """ents: block entities (centre x, y, dir, recipe). ports: {(x, y): fluid} for pipes that leave
    the block. Returns a list of problems (empty = fine)."""
    tiles = {}            # (x, y) -> node id ("p", x, y) for pipes/ptg
    conns = {}            # node -> set of nodes
    box_fluid = {}        # node -> fluid (machine fluid boxes)
    probs = []

    def link(a, b):
        conns.setdefault(a, set()).add(b)
        conns.setdefault(b, set()).add(a)
    ptgs = []
    for e in ents:
        if e["name"] in ("pipe", "pipe-to-ground"):
            t = (math.floor(e["x"]), math.floor(e["y"]))
            tiles[t] = e
            conns.setdefault(t, set())
            if e["name"] == "pipe-to-ground":
                ptgs.append((t, e["dir"]))

    def has_conn(t, toward):      # does the entity at tile t connect in direction `toward`?
        e = tiles.get(t)
        if not e:
            return False
        if e["name"] == "pipe":
            return True
        return e["dir"] == toward
    for t, e in tiles.items():
        dirs = [N, E, S, W] if e["name"] == "pipe" else [e["dir"]]
        for d in dirs:
            st = STEPD[d]
            u = (t[0] + st[0], t[1] + st[1])
            if u in tiles and has_conn(u, (d + 8) % 16):
                link(t, u)
    for t, d in ptgs:             # underground: towards the opposite of the facing, first ptg facing back
        ud = (d + 8) % 16
        st = STEPD[ud]
        for k in range(1, 12):
            u = (t[0] + st[0] * k, t[1] + st[1] * k)
            if u in tiles and tiles[u]["name"] == "pipe-to-ground":
                if tiles[u]["dir"] == ud:
                    if k > 11:
                        probs.append(f"underground too long at {t}")
                    link(t, u)
                break
    for i, e in enumerate(ents):
        if e["name"] not in FBOX or not e.get("recipe"):
            continue
        fin, fout = RECIPE_FLUIDS.get(e["recipe"], ([], []))
        ni = no = 0
        for (px, py), cd, kind in FBOX[e["name"]]:
            rx, ry = _rot((px, py), e["dir"])
            dd = (cd + e["dir"]) % 16
            st = STEPD[dd]
            t = (math.floor(e["x"] + rx) + st[0], math.floor(e["y"] + ry) + st[1])
            if kind == "in":
                f = fin[ni] if ni < len(fin) else None
                ni += 1
            else:
                f = fout[no] if no < len(fout) else None
                no += 1
            node = ("box", i, t)
            box_fluid[node] = f
            conns.setdefault(node, set())
            if t in tiles and has_conn(t, (dd + 8) % 16):
                link(node, t)
                if f is None:
                    probs.append(f"unused fluid box of {e['recipe']} at {t} is piped")
    seen = set()
    for start in conns:
        if start in seen or start not in tiles:
            continue
        comp, todo = [], [start]
        seen.add(start)
        while todo:
            a = todo.pop()
            comp.append(a)
            for b in conns[a]:
                if b not in seen:
                    seen.add(b)
                    todo.append(b)
        fl = {box_fluid[n] for n in comp if n in box_fluid and box_fluid[n]}
        fl |= {f for t, f in (ports or {}).items() if t in comp}
        if len(fl) > 1:
            probs.append(f"mixed fluids {sorted(fl)} in the network of {start}")
        if not fl:
            probs.append(f"pipe network at {start} reaches no machine or port")
        boxes = [n for n in comp if n in box_fluid]
        if not boxes and not any(t in comp for t in (ports or {})):
            probs.append(f"dead pipe at {start}")
    for node, f in box_fluid.items():
        if f and not conns[node]:
            probs.append(f"{f} box at {node[2]} is not connected")
    return probs


def oil2_block() -> dict:
    """Advanced oil processing for utility science: one refinery, heavy and light oil cracking,
    lubricant, sulfur -> sulfuric acid, plastic. Fluids run on four buses under the chemical plants
    (water y=9, heavy y=11, light y=13, petroleum y=15); every machine input reaches its bus through
    a pipe-to-ground pair, so buses cross each other underground. Out: plastic (belt, east),
    lubricant and sulfuric acid (pipes, north). In: crude oil, water (pipes, south), coal, iron
    (belts, north)."""
    ents = []

    def add(name, x, y, d=0, recipe=None):
        ents.append({"name": name, "x": x, "y": y, "dir": d, "recipe": recipe})

    def pipe(x, y):
        add("pipe", x + 0.5, y + 0.5)

    def ptg(x, y, d):
        add("pipe-to-ground", x + 0.5, y + 0.5, d)

    fl = {}
    plants = [(1, "lubricant"), (6, "heavy-oil-cracking"), (11, "light-oil-cracking"), (16, "sulfur"),
              (21, "sulfuric-acid"), (26, "plastic-bar")]
    for c, r in plants:
        add("chemical-plant", c + 0.5, 5.5, S, r)
    add("oil-refinery", 23.5, 20.5, N, "advanced-oil-processing")

    def down(x, bus, f):          # machine input at (x, 7) -> bus row `bus`
        ptg(x, 7, N)
        ptg(x, bus - 1, S)
        fl[(x, 7)] = fl[(x, bus - 1)] = f
    BUS = {"water": 9, "heavy-oil": 11, "light-oil": 13, "petroleum-gas": 15}
    down(7, 9, "water"); down(12, 9, "water"); down(17, 9, "water"); down(22, 9, "water")
    down(2, 11, "heavy-oil"); down(5, 11, "heavy-oil")
    down(10, 13, "light-oil")
    down(15, 15, "petroleum-gas"); down(27, 15, "petroleum-gas")
    # plant outputs into buses, down the gap column next to the plant
    for (ox, g, f) in [(7, 8, "light-oil"), (12, 13, "petroleum-gas")]:
        pipe(ox, 3); pipe(g, 3)
        ptg(g, 4, N)
        ptg(g, BUS[f] - 1, S)
        for t in [(ox, 3), (g, 3), (g, 4), (g, BUS[f] - 1)]:
            fl[t] = f
    # refinery outputs (top at y=17): heavy (21), light (23) up through undergrounds, petroleum (25) straight
    ptg(21, 17, S); ptg(21, 12, N); fl[(21, 17)] = fl[(21, 12)] = "heavy-oil"
    ptg(23, 17, S); ptg(23, 14, N); fl[(23, 17)] = fl[(23, 14)] = "light-oil"
    pipe(25, 17); pipe(25, 16); fl[(25, 17)] = fl[(25, 16)] = "petroleum-gas"
    # buses
    for x0, x1, f in [(7, 30, "water"), (2, 21, "heavy-oil"), (8, 23, "light-oil"), (13, 27, "petroleum-gas")]:
        for x in range(x0, x1 + 1):
            pipe(x, BUS[f])
            fl[(x, BUS[f])] = f
    # water: refinery input (22, 23) -> row 24 -> riser x=30 up to the water bus; port (30, 25)
    for t in [(22, 23), (22, 24)] + [(x, 24) for x in range(23, 31)] + [(30, y) for y in range(10, 24)]:
        pipe(*t)
        fl[t] = "water"
    # crude: refinery input (24, 23) under the water row to the port (24, 27)
    ptg(24, 23, N); ptg(24, 26, S); fl[(24, 23)] = fl[(24, 26)] = "crude-oil"
    # lubricant and acid leave north
    for x, f in [(2, "lubricant"), (22, "sulfuric-acid")]:
        for y in range(0, 4):
            pipe(x, y)
            fl[(x, y)] = f
    # items: sulfur -> acid plant, iron -> acid plant, coal -> plastic plant, plastic out east
    add(LI, 18.5, 5.5, W)
    add(FI, 21.5, 3.5, N)
    add(BELT, 21.5, 2.5, S)
    add(FI, 25.5, 3.5, N)
    add(BELT, 25.5, 2.5, S)                   # coal arrives from the north
    add(LI, 27.5, 3.5, S)
    for x in range(27, 30):
        add(BELT, x + 0.5, 1.5, E)
    ports = {(2, -1): "lubricant", (22, -1): "sulfuric-acid", (30, 25): "water", (24, 27): "crude-oil"}
    probs = fluid_check(ents, {(2, 0): "lubricant", (22, 0): "sulfuric-acid", (30, 24): "water", (24, 26): "crude-oil"})
    assert not probs, probs
    # every fluid-box target that has no pipe is marked so routed pipes keep away from it
    targets = []
    for e in ents:
        if e["name"] in FBOX:
            for (px, py), cd, _ in FBOX[e["name"]]:
                rx, ry = _rot((px, py), e["dir"])
                st = STEPD[(cd + e["dir"]) % 16]
                t = (math.floor(e["x"] + rx) + st[0], math.floor(e["y"] + ry) + st[1])
                if t not in fl:
                    targets.append([t[0], t[1]])
    dx, dy = 0, 1                 # footprint from (0, 0): the top row (y=-1) holds the out ports
    for e in ents:
        e["y"] += dy
    inputs = [{"name": "coal", "item": "coal", "x": 25, "y": 1 + dy, "dir": S},
              {"name": "iron", "item": "iron-plate", "x": 21, "y": 1 + dy, "dir": S},
              {"name": "crude", "item": "crude-oil", "x": 24, "y": 27 + dy, "dir": N, "fluid": True},
              {"name": "water", "item": "water", "x": 30, "y": 25 + dy, "dir": N, "fluid": True}]
    blk = {"product": "oil2", "tier": "mid", "w": 31, "h": 28, "entities": ents, "inputs": inputs,
           "forbidden": [(30, 1 + dy), (21, 0 + dy)], "machines": 7,
           "fluids": {f"{x},{y + dy}": f for (x, y), f in fl.items()},
           "fluid_targets": [[x, y + dy] for x, y in targets],
           "outputs": {"plastic-bar": {"x": 30, "y": 1 + dy, "dir": E}},
           "fluid_outputs": {"lubricant": {"x": 2, "y": -1 + dy, "dir": N}, "sulfuric-acid": {"x": 22, "y": -1 + dy, "dir": N}},
           "output": None}
    blk = _autopole(blk, POLE)
    for p in blk["inputs"]:
        p["ore"] = p["item"]
    return blk


def oil2_test() -> dict:
    """utility step 1: the advanced oil block alone (lubricant, acid and plastic dead-end)."""
    return {"product": "oil2-test", "tier": "mid", "rate_per_min": 0, "nodes": {"final": oil2_block()},
            "edges": [{"to": "final", "port": "coal", "from": "raw", "item": "coal", "rate": 0.4},
                      {"to": "final", "port": "iron", "from": "raw", "item": "iron-plate", "rate": 0.1},
                      {"to": "final", "port": "crude", "from": "raw", "item": "crude-oil", "rate": 15},
                      {"to": "final", "port": "water", "from": "raw", "item": "water", "rate": 2}]}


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


def utility(tier: str = "mid") -> dict:
    """Utility science pack, 5/min (mid tier, assembling machine 2 at speed 0.75; Factorio 2:
    3 low density structures + 2 processing units + 1 flying robot frame -> 3 packs in 21 s).
    Per second at 5/min (0.0278 crafts/s): final 1 machine, low density structure 2 (0.083/s;
    20 copper, 2 steel, 5 plastic each), processing unit 1 (0.056/s; 20 circuits, 2 advanced
    circuits, 5 sulfuric acid), flying robot frame 1, electric engine 1 (lubricant), engine 1,
    battery 1 chemical plant (sulfuric acid), advanced circuits 1, circuits 2 (1.47/s), cable 4 + 1,
    gears, pipes, steel (0.22/s), and the advanced oil block (plastic 0.64/s, lubricant 0.42/s,
    sulfuric acid 1.4/s). Circuits feed four blocks, steel three, plastic two (splitter hubs);
    sulfuric acid feeds two (one pipe network)."""
    nodes = {
        "final": row_block("utility-science-pack", 1, ["low-density-structure", "processing-unit"],
                           "flying-robot-frame", final=True, tier=tier),
        "lds": row_block("low-density-structure", 2, ["steel-plate", "plastic-bar"], "copper-plate", tier=tier),
        "pu": row_block("processing-unit", 1, ["electronic-circuit", "advanced-circuit"], fluid="sulfuric-acid"),
        "frame": row_block("flying-robot-frame", 1, ["electric-engine-unit", "battery"],
                           ["steel-plate", "electronic-circuit"], tier=tier),
        "eeu": row_block("electric-engine-unit", 1, ["engine-unit", "electronic-circuit"], fluid="lubricant"),
        "battery": row_block("battery", 1, ["iron-plate", "copper-plate"], fluid="sulfuric-acid",
                             machine="chemical-plant"),
        "engine": row_block("engine-unit", 1, ["steel-plate", "pipe"], "iron-gear-wheel", tier=tier),
        "adv": row_block("advanced-circuit", 1, ["electronic-circuit", "plastic-bar"], "copper-cable", tier=tier),
        "circuits": row_block("electronic-circuit", 3, ["iron-plate"], "copper-cable", tier=tier),
        "cable_c": row_block("copper-cable", 5, ["copper-plate"], tier=tier),
        "cable_a": row_block("copper-cable", 1, ["copper-plate"], tier=tier),
        "gears": row_block("iron-gear-wheel", 1, ["iron-plate"], tier=tier),
        "pipes": row_block("pipe", 1, ["iron-plate"], tier=tier),
        "steel": {"smelter": True, "input": "iron-plate", "output": "steel-plate", "rate": 0.33},
        "oil": oil2_block(),
    }
    edges = [
        {"to": "final", "port": "in1a", "from": "lds", "rate": 0.083},
        {"to": "final", "port": "in1b", "from": "pu", "rate": 0.056},
        {"to": "final", "port": "in2", "from": "frame", "rate": 0.028},
        {"to": "frame", "port": "in1a", "from": "eeu", "rate": 0.028},
        {"to": "frame", "port": "in1b", "from": "battery", "rate": 0.056},
        {"to": "frame", "port": "in2a", "from": "steel", "rate": 0.028},
        {"to": "frame", "port": "in2b", "from": "circuits", "rate": 0.083},
        {"to": "eeu", "port": "in1a", "from": "engine", "rate": 0.028},
        {"to": "eeu", "port": "in1b", "from": "circuits", "rate": 0.056},
        {"to": "pu", "port": "in1a", "from": "circuits", "rate": 1.11},
        {"to": "pu", "port": "in1b", "from": "adv", "rate": 0.11},
        {"to": "lds", "port": "in1a", "from": "steel", "rate": 0.167},
        {"to": "engine", "port": "in1a", "from": "steel", "rate": 0.028},
        {"to": "engine", "port": "in1b", "from": "pipes", "rate": 0.056},
        {"to": "engine", "port": "in2", "from": "gears", "rate": 0.028},
        {"to": "adv", "port": "in1a", "from": "circuits", "rate": 0.22},
        {"to": "adv", "port": "in2", "from": "cable_a", "rate": 0.44},
        {"to": "circuits", "port": "in2", "from": "cable_c", "rate": 4.4},
        {"to": "eeu", "port": "fluid", "from": "oil", "out": "lubricant", "fluid": True},
        {"to": "pu", "port": "fluid", "from": "oil", "out": "sulfuric-acid", "fluid": True},
        {"to": "battery", "port": "fluid", "from": "oil", "out": "sulfuric-acid", "fluid": True},
        {"to": "lds", "port": "in1b", "from": "oil", "out": "plastic-bar", "rate": 0.42},
        {"to": "adv", "port": "in1b", "from": "oil", "out": "plastic-bar", "rate": 0.22},
        {"to": "oil", "port": "crude", "from": "raw", "item": "crude-oil", "rate": 22},
        {"to": "oil", "port": "water", "from": "raw", "item": "water", "rate": 2},
        {"to": "oil", "port": "coal", "from": "raw", "item": "coal", "rate": 0.35},
        {"to": "oil", "port": "iron", "from": "raw", "item": "iron-plate", "rate": 0.05},
        {"to": "lds", "port": "in2", "from": "raw", "item": "copper-plate", "rate": 1.67},
        {"to": "battery", "port": "in1a", "from": "raw", "item": "iron-plate", "rate": 0.06},
        {"to": "battery", "port": "in1b", "from": "raw", "item": "copper-plate", "rate": 0.06},
        {"to": "circuits", "port": "in1", "from": "raw", "item": "iron-plate", "rate": 1.5},
        {"to": "cable_c", "port": "in1", "from": "raw", "item": "copper-plate", "rate": 2.5},
        {"to": "cable_a", "port": "in1", "from": "raw", "item": "copper-plate", "rate": 0.22},
        {"to": "gears", "port": "in1", "from": "raw", "item": "iron-plate", "rate": 0.06},
        {"to": "pipes", "port": "in1", "from": "raw", "item": "iron-plate", "rate": 0.06},
        {"to": "steel", "port": "in", "from": "raw", "item": "iron-plate", "rate": 1.25},
    ]
    # blocks keep 5 tiles apart (3 elsewhere): with 18 blocks the belts between them need the room
    # laid out as a main bus (planner.plan_bus): blocks in a row along belts of plates and products
    return {"product": "utility-science-pack", "tier": tier, "rate_per_min": 5, "nodes": nodes, "edges": edges,
            "bus": True}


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
                  "production-science-pack": production("mid"), "oil2-test": oil2_test(),
                  "utility-science-pack": utility("mid")}}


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
