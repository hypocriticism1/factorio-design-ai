"""Normalisation of blueprint JSON and the hashes used for 5-level duplicate detection.

Levels
  1. raw   - sha256 of the exchange string (whitespace stripped)
  2. norm  - sha256 of canonical JSON: entity_number removed and remapped in wires,
             entities/tiles/wires sorted, metadata (label, description, icons, version
             build number) excluded. All functional fields (recipe, filters, circuit
             conditions, schedules, belt direction, ...) are INCLUDED.
  3. shift - like 2 but translated so the bounding box starts at an even origin
             (even keeps 2x2 rail-grid parity).
  4. pose  - minimum over the 8 rotations/reflections of a coarse structure
             (name, position, direction, recipe, io-type). Only a *similarity candidate*.
  5. pattern - feature vector (entity/recipe histogram, wire counts, sorted bbox) used
             for cosine-similarity candidate search.
Levels 2 and 3 always include the version family so 1.x and 2.x never merge.
"""
from __future__ import annotations

import hashlib
import json
import math
from collections import Counter

from ..gamedata import load as load_gamedata
from .versions import GameVersion, migrate_entity_name, to_16dir

META_KEYS = {"label", "description", "icons", "version", "item", "label_color"}
Q = 256.0  # quantisation for float positions


def _q(v) -> float:
    return round(float(v) * Q) / Q


def _dumps(o) -> str:
    return json.dumps(o, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def sha(s: str | bytes) -> str:
    if isinstance(s, str):
        s = s.encode("utf-8")
    return hashlib.sha256(s).hexdigest()


def legacy_wires(entities: list[dict]) -> list[list[int]]:
    """Convert 1.x `connections`/`neighbours` into 2.x-style wire tuples."""
    wires = []
    for e in entities:
        n = e.get("entity_number")
        conns = e.get("connections") or {}
        if isinstance(conns, dict):
            for point, colors in conns.items():
                if point in ("Cu0", "Cu1"):
                    for t in colors or []:
                        wires.append([n, 5 if point == "Cu0" else 6, t.get("entity_id"), 5 + int(t.get("wire_id", 0))])
                    continue
                if not isinstance(colors, dict):
                    continue
                p = int(point) if str(point).isdigit() else 1
                for color, targets in colors.items():
                    base = 1 if color == "red" else 2
                    for t in targets or []:
                        tp = int(t.get("circuit_id", 1))
                        wires.append([n, base + 2 * (p - 1), t.get("entity_id"), base + 2 * (tp - 1)])
        for nb in e.get("neighbours") or []:
            wires.append([n, 5, nb, 5])
    # each connection appears on both ends in 1.x; dedupe undirected. Coerce malformed ids to -1.
    def _i(v):
        try:
            return int(v)
        except (TypeError, ValueError):
            return -1
    wires = [[_i(a), _i(ca), _i(b), _i(cb)] for a, ca, b, cb in wires]
    seen, out = set(), []
    for a, ca, b, cb in wires:
        key = tuple(sorted([(a, ca), (b, cb)]))
        if key not in seen:
            seen.add(key)
            out.append([a, ca, b, cb])
    return out


def wires_of(body: dict) -> list[list[int]]:
    if isinstance(body.get("wires"), list):
        return [w for w in body["wires"] if isinstance(w, list) and len(w) == 4]
    return legacy_wires(body.get("entities") or [])


def _entity_core(e: dict) -> dict:
    out = {k: v for k, v in e.items() if k not in ("entity_number", "connections", "neighbours", "position")}
    p = e.get("position") or {}
    out["position"] = {"x": _q(p.get("x", 0)), "y": _q(p.get("y", 0))}
    return out


def canonical(body: dict, version: GameVersion | None, shift: bool = False) -> dict:
    ents = body.get("entities") or []
    tiles = body.get("tiles") or []
    dx = dy = 0.0
    if shift:
        dx, dy = origin_shift(body, version)
    cores = []
    for e in ents:
        c = _entity_core(e)
        c["position"]["x"] = _q(c["position"]["x"] - dx)
        c["position"]["y"] = _q(c["position"]["y"] - dy)
        cores.append((e.get("entity_number"), c))
    order = sorted(range(len(cores)), key=lambda i: _dumps(cores[i][1]))
    remap = {cores[i][0]: rank for rank, i in enumerate(order)}
    wires = []
    for a, ca, b, cb in wires_of(body):
        ra, rb = remap.get(a, -1), remap.get(b, -1)
        wires.append(sorted([[ra, ca], [rb, cb]]))
    wires.sort()
    tl = sorted(([t.get("name"), _q(t.get("position", {}).get("x", 0) - dx), _q(t.get("position", {}).get("y", 0) - dy)]
                 for t in tiles if isinstance(t, dict)), key=_dumps)
    extras = {k: v for k, v in body.items() if k not in META_KEYS and k not in ("entities", "tiles", "wires")}
    fam = version.family if version else "unknown"
    return {"family": fam, "entities": [cores[i][1] for i in order], "tiles": tl, "wires": wires, "extras": extras}


def footprint(name: str, x: float, y: float, d16: int):
    gd = load_gamedata()
    w, h = gd.size(name, d16)
    return x - w / 2.0, y - h / 2.0, x + w / 2.0, y + h / 2.0


def origin_shift(body: dict, version: GameVersion | None) -> tuple[float, float]:
    xs, ys = [], []
    for e in body.get("entities") or []:
        p = e.get("position") or {}
        name = migrate_entity_name(e.get("name", ""), version)
        x1, y1, _, _ = footprint(name, float(p.get("x", 0)), float(p.get("y", 0)), to_16dir(e.get("direction", 0), version))
        xs.append(x1)
        ys.append(y1)
    for t in body.get("tiles") or []:
        p = t.get("position") or {}
        xs.append(float(p.get("x", 0)))
        ys.append(float(p.get("y", 0)))
    if not xs:
        return 0.0, 0.0
    return 2 * math.floor(min(xs) / 2), 2 * math.floor(min(ys) / 2)


def h_raw(s: str) -> str:
    return sha("".join(s.split()))


def h_norm(body: dict, version: GameVersion | None) -> str:
    return sha(_dumps(canonical(body, version, shift=False)))


def h_shift(body: dict, version: GameVersion | None) -> str:
    return sha(_dumps(canonical(body, version, shift=True)))


def _coarse(body: dict, version: GameVersion | None):
    out = []
    for e in body.get("entities") or []:
        p = e.get("position") or {}
        out.append((migrate_entity_name(e.get("name", ""), version), float(p.get("x", 0)), float(p.get("y", 0)),
                    to_16dir(e.get("direction", 0), version), e.get("recipe"), e.get("type")))
    for t in body.get("tiles") or []:
        p = t.get("position") or {}
        out.append(("tile:" + str(t.get("name")), float(p.get("x", 0)) + 0.5, float(p.get("y", 0)) + 0.5, 0, None, None))
    return out


def h_pose(body: dict, version: GameVersion | None) -> str:
    base = _coarse(body, version)
    if not base:
        return sha("empty")
    best = None
    for refl in (False, True):
        for k in range(4):
            pts = []
            for name, x, y, d, r, t in base:
                if refl:
                    x, d = -x, (16 - d) % 16
                for _ in range(k):
                    x, y = -y, x
                d = (d + 4 * k) % 16
                pts.append((name, x, y, d, r, t))
            mx = min(p[1] for p in pts)
            my = min(p[2] for p in pts)
            mx, my = 2 * math.floor(mx / 2), 2 * math.floor(my / 2)
            canon = sorted((n, _q(x - mx), _q(y - my), d, r or "", t or "") for n, x, y, d, r, t in pts)
            h = sha(_dumps(canon))
            if best is None or h < best:
                best = h
    return best


def pattern_features(body: dict, version: GameVersion | None, width: int, height: int) -> dict:
    c = Counter()
    for e in body.get("entities") or []:
        c["e:" + migrate_entity_name(e.get("name", ""), version)] += 1
        if e.get("recipe"):
            c["r:" + str(e["recipe"])] += 1
    for t in body.get("tiles") or []:
        c["t:" + str(t.get("name"))] += 1
    w = wires_of(body)
    c["w:circuit"] = sum(1 for x in w if x[1] <= 4)
    c["w:copper"] = sum(1 for x in w if x[1] >= 5)
    return {"hist": dict(c), "dims": sorted([width, height])}


def cosine(a: dict, b: dict) -> float:
    keys = set(a) | set(b)
    dot = sum(a.get(k, 0) * b.get(k, 0) for k in keys)
    na = math.sqrt(sum(v * v for v in a.values()))
    nb = math.sqrt(sum(v * v for v in b.values()))
    return dot / (na * nb) if na and nb else 0.0
