"""PoC planner: random-map scan -> placed, connected, powered electronic-circuit factory.

Pipeline (all positions in absolute map tiles):
  1. iron and copper: a mining column (belt + drill pairs) on the best ore spot near spawn,
     the belt continues south into a smelting column (inserter, electric furnace, inserter, belt)
  2. the SimpleCircuitGenerator block (iron in on top, copper in at the bottom) placed between
     both smelting outputs, with a chest sink at the end of the circuit lane
  3. plate belts routed with BFS around water, cliffs and everything already planned
  4. solar + accumulator field (substation cells) sized from the estimated load
  5. every pole wired to its near neighbours; separate networks bridged with extra poles
The game itself decides placement validity when the plan is built (ghost -> revive).
Simplifications (reported, not hidden): entities are script-built (no research, no
crafting), the map is peaceful, trees/rocks in footprints are removed as a player would.
"""
from __future__ import annotations

import heapq
import math
from collections import defaultdict
from dataclasses import dataclass, field

from ..adapters.blocks import BLOCKS
from ..gamedata import load as load_gd

N, E, S, W = 0, 4, 8, 12
REACH = {"medium-electric-pole": 9, "substation": 18}
ROUTE_MARGIN = 30
POCKET = 600


@dataclass
class Scan:
    seed: str
    radius: int
    ore: dict = field(default_factory=lambda: defaultdict(dict))   # name -> {(tx,ty): amount}
    blocked: set = field(default_factory=set)                       # water / cliffs

    @classmethod
    def parse(cls, text: str) -> "Scan":
        sc = cls("?", 0)
        for line in text.splitlines():
            p = line.split("\t")
            if p[0] == "S":
                sc.seed, sc.radius = p[1], int(p[2])
            elif p[0] == "R":
                sc.ore[p[1]][(math.floor(float(p[2])), math.floor(float(p[3])))] = int(p[4])
            elif p[0] == "W":
                sc.blocked.add((int(p[1]), int(p[2])))
            elif p[0] == "C":
                x1, y1, x2, y2 = map(float, p[1:5])
                for x in range(math.floor(x1), math.ceil(x2)):
                    for y in range(math.floor(y1), math.ceil(y2)):
                        sc.blocked.add((x, y))
        return sc


class _Sat:
    """Summed-area table of non-free tiles over a window, for O(1) 'is this rectangle free' queries."""

    def __init__(self, plan, x0, y0, x1, y1):
        self.x0, self.y0, w = x0, y0, x1 - x0 + 1
        self.w = w
        rows = []
        prev = [0] * (w + 1)
        for y in range(y0, y1 + 1):
            row = [0] * (w + 1)
            acc = 0
            for i in range(w):
                acc += 0 if plan.free([(x0 + i, y)]) else 1
                row[i + 1] = prev[i + 1] + acc
            rows.append(row)
            prev = row
        self.rows = rows

    def blocked(self, x, y, w, h):
        """number of non-free tiles in the w x h rectangle with top-left (x, y) (must lie in the window)"""
        i0, i1, j0, j1 = x - self.x0, x - self.x0 + w, y - self.y0, y - self.y0 + h
        def at(i, j):
            return 0 if j == 0 else self.rows[j - 1][i]
        return at(i1, j1) - at(i0, j1) - at(i1, j0) + at(i0, j0)


class Plan:
    def __init__(self, scan: Scan):
        self.scan = scan
        self.ents: list[dict] = []
        self.occ: dict[tuple[int, int], int] = {}
        self.forbidden: set = set()     # tiles that a dead-end belt points into
        self.notes: list[str] = []

    def free(self, tiles) -> bool:
        return all(t not in self.occ and t not in self.scan.blocked and t not in self.forbidden for t in tiles)

    @staticmethod
    def tiles(cx, cy, w, h):
        x0, y0 = round(cx - w / 2), round(cy - h / 2)
        return [(x0 + i, y0 + j) for i in range(w) for j in range(h)]

    def add(self, name, cx, cy, dir=0, recipe=None, w=None, h=None, check=True):
        if w is None:
            w, h = load_gd().size(name, dir)
        ts = self.tiles(cx, cy, w, h)
        if check and not self.free(ts):
            raise ValueError(f"tile conflict placing {name} at {cx},{cy}")
        idx = len(self.ents)
        self.ents.append({"name": name, "x": cx, "y": cy, "w": w, "h": h, "dir": dir, "recipe": recipe})
        for t in ts:
            self.occ[t] = idx
        return idx

    def can(self, name, cx, cy, dir=0):
        w, h = load_gd().size(name, dir)
        return self.free(self.tiles(cx, cy, w, h))

    # ------------------------------------------------------------------ mining + smelting
    def mining_smelting(self, ore: str, pairs: int, furnaces: int, near=(0, 0), rank: int = 0):
        tiles = self.scan.ore.get(ore) or {}
        if not tiles:
            raise ValueError(f"no {ore} in scan")
        xs = [t[0] for t in tiles]
        ys = [t[1] for t in tiles]
        cache = self.scan.__dict__.setdefault("_score_cache", {})
        if (ore, pairs) not in cache:     # ore coverage does not depend on the plan: score once per scan
            sites = []
            for bx in range(min(xs), max(xs) + 1):
                for y0 in range(min(ys) - 2, max(ys) + 1):
                    score = self._mining_score(tiles, bx, y0, pairs)
                    if score is not None:
                        sites.append((bx, y0, score))
            cache[(ore, pairs)] = sites
        cands = []
        for bx, y0, score in cache[(ore, pairs)]:
            if True:
                if not self._layout_free(bx, y0, pairs, furnaces):
                    continue
                dist = math.hypot(bx - near[0], y0 - near[1])
                cands.append(((-min(score, 25), dist), bx, y0))  # enough ore first, then closeness
        if not cands:
            raise ValueError(f"no feasible {ore} site")
        cands.sort()
        # rank > 0 picks a later candidate that is clearly different (>= 12 tiles away) from earlier ones
        picked = []
        for c in cands:
            if all(abs(c[1] - q[1]) + abs(c[2] - q[2]) >= 12 for q in picked):
                picked.append(c)
            if len(picked) > rank:
                break
        _, bx, y0 = picked[min(rank, len(picked) - 1)]
        return self._place_column(ore, bx, y0, pairs, furnaces)

    @staticmethod
    def _mining_score(tiles, bx, y0, pairs):
        worst = None
        for k in range(pairs):
            for cx in (bx - 1.5, bx + 2.5):
                cy = y0 + 3 * k + 1.5
                n = 0
                for x in range(math.floor(cx - 2.5), math.floor(cx + 2.5)):
                    for y in range(math.floor(cy - 2.5), math.floor(cy + 2.5)):
                        if tiles.get((x, y), 0) > 0:
                            n += 1
                if n < 12:
                    return None
                worst = n if worst is None else min(worst, n)
        return worst

    def _layout_free(self, bx, y0, pairs, furnaces):
        yf = y0 + 3 * pairs
        ys = range(y0, yf + 3 * furnaces + 2)
        xs = range(bx - 5, bx + 8)
        return all((x, y) not in self.scan.blocked and (x, y) not in self.occ for x in xs for y in ys)

    def _place_column(self, ore, bx, y0, pairs, furnaces):
        yf = y0 + 3 * pairs
        y_end = yf + 3 * furnaces
        for y in range(y0, y_end):
            self.add("transport-belt", bx + 0.5, y + 0.5, S)
        self.forbidden.add((bx, y_end))
        for k in range(pairs):
            cy = y0 + 3 * k + 1.5
            self.add("electric-mining-drill", bx - 1.5, cy, E)
            self.add("electric-mining-drill", bx + 2.5, cy, W)
        y = y0 + 1
        while True:
            self.add("medium-electric-pole", bx - 3.5, y + 0.5)
            self.add("medium-electric-pole", bx + 4.5, y + 0.5)
            if y >= yf - 5:
                break
            y += 6
        for k in range(furnaces):
            top = yf + 3 * k
            self.add("medium-electric-pole", bx + 1.5, top + 0.5)
            self.add("fast-inserter", bx + 1.5, top + 1.5, W)
            self.add("electric-furnace", bx + 3.5, top + 1.5)
            self.add("medium-electric-pole", bx + 5.5, top + 0.5)
            self.add("fast-inserter", bx + 5.5, top + 1.5, W)
        for y in range(yf, y_end):
            self.add("transport-belt", bx + 6.5, y + 0.5, S)
        self.notes.append(f"{ore}: mining column x={bx} y={y0}..{yf} ({2 * pairs} drills), "
                          f"{furnaces} electric furnaces down to y={y_end}")
        return (bx + 6, y_end)   # first tile of the outgoing plate belt

    # ------------------------------------------------------------------ circuit block
    def circuit_block_candidates(self, center, radius=70, block=None):
        block = block or BLOCKS["electronic-circuit"]
        bw, bh = block["w"] + 4, block["h"] + 5
        fx, fy = math.floor(center[0]), math.floor(center[1])
        sat = _Sat(self, fx - radius - 2, fy - radius - 2, fx + radius - 3 + bw, fy + radius - 3 + bh)
        cands = []
        for dx in range(-radius, radius + 1, 2):
            for dy in range(-radius, radius + 1, 2):
                cx, cy = fx + dx, fy + dy
                if sat.blocked(cx - 2, cy - 2, bw, bh) == 0:
                    cands.append((math.hypot(dx, dy), cx, cy))
        cands.sort()
        return [(c[1], c[2]) for c in cands]

    def place_block(self, block, cx, cy):
        """Place a production block (adapters/blocks.py) with its footprint's top-left at (cx, cy).
        Returns the absolute input-port tiles {ore: (x, y, dir)}."""
        for e in block["entities"]:
            self.add(e["name"], cx + e["x"], cy + e["y"], e.get("dir", 0), e.get("recipe"))
        ports = {p["ore"]: (cx + p["x"], cy + p["y"], p["dir"]) for p in block["inputs"]}
        port_tiles = {(x, y) for x, y, _ in ports.values()}
        for x, y in block["forbidden"]:
            self.forbidden.add((cx + x, cy + y))
        for i in range(block["w"]):                    # no routed belt may wander through the block
            for j in range(block["h"]):
                t = (cx + i, cy + j)
                if t not in self.occ and t not in port_tiles:
                    self.forbidden.add(t)
        self.notes.append(f"{block['product']} block at ({cx},{cy}) {block['w']}x{block['h']}, "
                          f"{block['rate_per_min']}/min theoretical")
        return ports

    def place_circuit_block(self, cx, cy):
        ports = self.place_block(BLOCKS["electronic-circuit"], cx, cy)
        return ports["iron-ore"][:2], ports["copper-ore"][:2]

    # ------------------------------------------------------------------ belt routing
    def route(self, start, goal, last_dir=E, limit=200000):
        """A* over free tiles; returns list of tiles start..goal (goal must be free)."""
        if not self.free([start]) or not self.free([goal]):
            return None
        # search only a box around start and goal: an unreachable goal would otherwise flood the map
        bx0, bx1 = min(start[0], goal[0]) - ROUTE_MARGIN, max(start[0], goal[0]) + ROUTE_MARGIN
        by0, by1 = min(start[1], goal[1]) - ROUTE_MARGIN, max(start[1], goal[1]) + ROUTE_MARGIN
        inbox = lambda t: bx0 <= t[0] <= bx1 and by0 <= t[1] <= by1   # noqa: E731
        # fast fail: if either end sits in a small closed pocket that does not contain the other end,
        # A* would search the whole box for nothing (same result, much faster)
        for a, b in ((goal, start), (start, goal)):
            seen, todo = {a}, [a]
            while todo and len(seen) <= POCKET:
                t = todo.pop()
                for d in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                    n = (t[0] + d[0], t[1] + d[1])
                    if n not in seen and inbox(n) and self.free([n]):
                        seen.add(n)
                        todo.append(n)
            if not todo and len(seen) <= POCKET and b not in seen:
                return None
        openq = [(0, start)]
        came = {start: None}
        g = {start: 0}
        while openq and len(came) < limit:
            _, cur = heapq.heappop(openq)
            if cur == goal:
                break
            for d in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                nx = (cur[0] + d[0], cur[1] + d[1])
                if not (bx0 <= nx[0] <= bx1 and by0 <= nx[1] <= by1):
                    continue
                if nx in came or not self.free([nx]):
                    continue
                prev = came[cur]
                turn = 1 if prev and (cur[0] - prev[0], cur[1] - prev[1]) != d else 0
                g[nx] = g[cur] + 1 + 0.2 * turn
                came[nx] = cur
                heapq.heappush(openq, (g[nx] + abs(goal[0] - nx[0]) + abs(goal[1] - nx[1]), nx))
        if goal not in came:
            return None
        path = [goal]
        while came[path[-1]] is not None:
            path.append(came[path[-1]])
        return path[::-1]

    def lay_belt(self, path, last_dir=E):
        dirs = {(1, 0): E, (-1, 0): W, (0, 1): S, (0, -1): N}
        for i, t in enumerate(path):
            d = last_dir if i == len(path) - 1 else dirs[(path[i + 1][0] - t[0], path[i + 1][1] - t[1])]
            self.add("transport-belt", t[0] + 0.5, t[1] + 0.5, d)
        # poles beside the belt every 7 tiles
        for i in range(0, len(path), 7):
            x, y = path[i]
            for ox, oy in ((0, -1), (0, 1), (-1, 0), (1, 0), (1, 1), (-1, -1)):
                if self.can("medium-electric-pole", x + ox + 0.5, y + oy + 0.5):
                    self.add("medium-electric-pole", x + ox + 0.5, y + oy + 0.5)
                    break

    # ------------------------------------------------------------------ power
    def load_kw(self):
        per = {"electric-mining-drill": 90, "electric-furnace": 180, "assembling-machine-2": 150,
               "fast-inserter": 15}
        return sum(per.get(e["name"], 0) for e in self.ents)

    def solar_field(self, near):
        load = self.load_kw() * 1.15
        panels = math.ceil(load / 42.0)           # 60 kW peak, ~70 % average over a day
        accus = math.ceil(panels * 0.84)          # night buffer ratio
        cells = max(math.ceil(panels / 18), math.ceil(accus / 14))
        cols = max(1, round(math.sqrt(cells)))
        rows = math.ceil(cells / cols)
        W_, H_ = 18 * cols, 18 * rows
        best = None
        nx0, ny0 = int(near[0]), int(near[1])
        sat = _Sat(self, nx0 - 91, ny0 - 91, nx0 + 90 + W_, ny0 + 90 + H_)
        for dx in range(-90, 91, 3):
            for dy in range(-90, 91, 3):
                x0, y0 = nx0 + dx, ny0 + dy
                if sat.blocked(x0 - 1, y0 - 1, W_ + 2, H_ + 2) == 0:
                    d = math.hypot(dx, dy)
                    if best is None or d < best[0]:
                        best = (d, x0, y0)
        if best is None:
            raise ValueError("no room for the solar field")
        _, x0, y0 = best
        left_p, left_a = panels, accus
        for c in range(cells):
            ox, oy = x0 + 18 * (c % cols), y0 + 18 * (c // cols)
            self.add("substation", ox + 9, oy + 9)
            for i in range(6):
                for j in range(6):
                    if i in (2, 3) and j in (2, 3):
                        continue
                    sx, sy = ox + 3 * i, oy + 3 * j
                    if left_p > 0 and (left_p >= left_a * 18 / 14 or left_a == 0):
                        self.add("solar-panel", sx + 1.5, sy + 1.5)
                        left_p -= 1
                    elif left_a > 0:
                        self.add("accumulator", sx + 1, sy + 1)
                        left_a -= 1
        self.notes.append(f"solar field at ({x0},{y0}) {W_}x{H_}: {panels} panels, {accus} accumulators, "
                          f"{cells} substations; estimated load {load:.0f} kW")

    # ------------------------------------------------------------------ wiring
    def wires(self):
        poles = [i for i, e in enumerate(self.ents) if e["name"] in REACH]
        wires = []
        parent = {i: i for i in poles}

        def find(i):
            while parent[i] != i:
                parent[i] = parent[parent[i]]
                i = parent[i]
            return i
        for _ in range(60):
            wires.clear()
            for i in poles:
                parent[i] = i
            for a in poles:
                ea = self.ents[a]
                near = []
                for b in poles:
                    if b <= a:
                        continue
                    eb = self.ents[b]
                    d = math.hypot(ea["x"] - eb["x"], ea["y"] - eb["y"])
                    if d <= min(REACH[ea["name"]], REACH[eb["name"]]):
                        near.append((d, b))
                for d, b in sorted(near)[:5]:
                    wires.append((a, b))
                    parent[find(a)] = find(b)
            comps = defaultdict(list)
            for i in poles:
                comps[find(i)].append(i)
            if len(comps) <= 1:
                break
            # bridge the two closest components with medium poles on a straight line
            groups = list(comps.values())
            best = None
            for gi in range(len(groups)):
                for gj in range(gi + 1, len(groups)):
                    for a in groups[gi]:
                        for b in groups[gj]:
                            ea, eb = self.ents[a], self.ents[b]
                            d = math.hypot(ea["x"] - eb["x"], ea["y"] - eb["y"])
                            if best is None or d < best[0]:
                                best = (d, a, b)
            d, a, b = best
            ea, eb = self.ents[a], self.ents[b]
            steps = math.ceil(d / 8)
            for s_ in range(1, steps):
                tx = ea["x"] + (eb["x"] - ea["x"]) * s_ / steps
                ty = ea["y"] + (eb["y"] - ea["y"]) * s_ / steps
                placed = False
                for r in range(0, 3):
                    for ox in range(-r, r + 1):
                        for oy in range(-r, r + 1):
                            px, py = math.floor(tx) + ox + 0.5, math.floor(ty) + oy + 0.5
                            if not placed and self.can("medium-electric-pole", px, py):
                                poles.append(self.add("medium-electric-pole", px, py))
                                parent[poles[-1]] = poles[-1]
                                placed = True
                if not placed:
                    self.notes.append(f"could not bridge networks near ({tx:.0f},{ty:.0f})")
        self.notes.append(f"{len(poles)} poles, {len(wires)} wires, networks={len(comps)}")
        return [(a + 1, b + 1) for a, b in wires]     # Lua is 1-based

    # ------------------------------------------------------------------ output
    def to_lua(self, wires) -> str:
        def q(v):
            return "nil" if v is None else (f'"{v}"' if isinstance(v, str) else repr(v))
        rows = [f'{{name={q(e["name"])}, x={e["x"]}, y={e["y"]}, w={e["w"]}, h={e["h"]}, dir={e["dir"]}'
                + (f', recipe={q(e["recipe"])}' if e["recipe"] else "") + "}," for e in self.ents]
        return ("return {\nentities = {\n" + "\n".join(rows) + "\n},\nwires = {\n"
                + "\n".join(f"{{{a}, {b}}}," for a, b in wires) + "\n},\n}\n")


def plan_factory(scan: Scan, product: str = "electronic-circuit", solar: bool = True) -> tuple[Plan, list]:
    block = BLOCKS[product]
    last_err = None
    specs = [(ore, *block["mining"][ore]) for ore in ("iron-ore", "copper-ore")]
    tries = [(order, rank, attempt) for attempt in range(2) for rank in range(4) for order in (0, 1)]
    for order, rank, attempt in tries:
        p = Plan(scan)
        try:
            outs = {}
            for k, (ore, pairs, furn) in enumerate(specs if order == 0 else specs[::-1]):
                outs[ore] = p.mining_smelting(ore, pairs=pairs, furnaces=furn, rank=rank if k == 0 else 0)
            iron_out, copper_out = outs["iron-ore"], outs["copper-ore"]
            p.notes.append(f"site search: order={'iron,copper' if order == 0 else 'copper,iron'} rank={rank}")
            mid = ((iron_out[0] + copper_out[0]) / 2, (iron_out[1] + copper_out[1]) / 2)
            done = False
            for cx, cy in p.circuit_block_candidates(mid, block=block)[attempt * 5: attempt * 5 + 40]:
                snapshot = (list(p.ents), dict(p.occ), set(p.forbidden), list(p.notes))
                try:
                    ports = p.place_block(block, cx, cy)
                    lens = []
                    for ore in ("iron-ore", "copper-ore"):
                        gx, gy, gd = ports[ore]
                        path = p.route(outs[ore], (gx, gy))
                        if not path:
                            raise ValueError(f"no {ore.split('-')[0]} path")
                        p.lay_belt(path, gd)
                        lens.append(len(path))
                    p.notes.append(f"belts: iron {lens[0]} tiles, copper {lens[1]} tiles")
                    done = True
                    break
                except ValueError as e:
                    last_err = e
                    p.ents, p.occ, p.forbidden, p.notes = snapshot
            if not done:
                raise ValueError(f"no block site with routable belts ({last_err})")
            if solar:
                p.solar_field((cx + 5, cy + 5))
            wires = p.wires()
            return p, wires
        except ValueError as e:
            last_err = e
    raise RuntimeError(f"planning failed: {last_err}")


def plan_circuit_factory(scan: Scan) -> tuple[Plan, list]:
    return plan_factory(scan, "electronic-circuit")
