"""Convert "fatul" JSON (used by Preladon/brians-blueprints tools/fbp.py) back to game JSON.

Independent re-implementation of the documented format, written after reading the tool:
  * entities may lack `entity_number`; missing ones are numbered in list order, skipping used ids
  * references are relative: {"entity_rel": "dx,dy[,hash]"} instead of {"entity_id": n},
    and `neighbours` lists hold "dx,dy[,hash]" strings; dx/dy are in tiles from the referring
    entity, positions are compared on a 1/16-tile grid
  * schedules[].locomotives hold "dx,dy[,hash]" relative to the blueprint's minimum (x, y)
  * `shift_x` / `shift_y` on the blueprint must be ADDED to every entity position and removed
When several entities share a position the hash disambiguates; we compare a best-effort hash
and otherwise take the first candidate (counted in `stats["ambiguous"]`).

The game rejects the fatul form outright (verified in Factorio 2.1.25), so this matters.
"""
from __future__ import annotations

import hashlib
import json

M = 16
VOLATILE = ("connections", "position", "entity_id", "entity_number", "entity_rel", "neighbours")


def is_fatul(obj) -> bool:
    bp = obj.get("blueprint") if isinstance(obj, dict) else None
    if not isinstance(bp, dict):
        return False
    if "shift_x" in bp or "shift_y" in bp:
        return True
    ents = bp.get("entities") or []
    if ents and any("entity_number" not in e for e in ents):
        return True
    return "entity_rel" in json.dumps(ents)


def _pos(p) -> tuple[int, int]:
    return round(float(p["x"]) * M), round(float(p["y"]) * M)


SORT_ORDER = {"name": "0", "item": "1", "label": "2", "description": "3"}


def _ordered(o):
    """Key order used by the tool: name, item, label, description, simple values, then complex, alpha."""
    if isinstance(o, dict):
        o = {k: _ordered(v) for k, v in o.items()}
        key = lambda k: SORT_ORDER.get(k, "9" if isinstance(o[k], (dict, list)) else "8") + k
        return {k: o[k] for k in sorted(o, key=key)}
    if isinstance(o, list):
        return [_ordered(v) for v in o]
    return o


def _hash(entity: dict) -> str:
    def strip(o):
        if isinstance(o, dict):
            return {k: strip(v) for k, v in o.items() if k not in VOLATILE}
        if isinstance(o, list):
            return [strip(v) for v in o]
        return o
    s = json.dumps(_ordered(strip(entity)), ensure_ascii=False, separators=(",", ":"))
    return hashlib.md5(s.encode()).hexdigest()[:4]


def convert(obj: dict, stats: dict | None = None) -> dict:
    """Return a game-format copy of a fatul {"blueprint": ...} object (index key dropped)."""
    stats = stats if stats is not None else {}
    obj = json.loads(json.dumps(obj))
    obj.pop("index", None)
    bp = obj["blueprint"]
    ents = bp.get("entities") or []
    used = {e["entity_number"] for e in ents if isinstance(e.get("entity_number"), int)}
    nxt = 1
    for e in ents:
        if "entity_number" not in e:
            while nxt in used:
                nxt += 1
            e["entity_number"] = nxt
            used.add(nxt)
    by_pos: dict[tuple[int, int], list[dict]] = {}
    for e in ents:
        by_pos.setdefault(_pos(e["position"]), []).append(e)
    min_x = min((_pos(e["position"])[0] for e in ents), default=0)
    min_y = min((_pos(e["position"])[1] for e in ents), default=0)

    def resolve(rel: str, fx: int, fy: int) -> int | None:
        parts = rel.split(",", 2)
        p = (fx + round(float(parts[0]) * M), fy + round(float(parts[1]) * M))
        cands = by_pos.get(p) or []
        if not cands:
            stats["unresolved"] = stats.get("unresolved", 0) + 1
            return None
        if len(cands) > 1 and len(parts) == 3:
            match = [c for c in cands if _hash(c) == parts[2]]
            if match:
                return match[0]["entity_number"]
            stats["ambiguous"] = stats.get("ambiguous", 0) + 1
        return cands[0]["entity_number"]

    def walk(o, fx, fy, key=None):
        if isinstance(o, dict):
            for k, v in list(o.items()):
                walk(v, fx, fy, k)
            if "entity_rel" in o:
                eid = resolve(o.pop("entity_rel"), fx, fy)
                if eid is not None:
                    o["entity_id"] = eid
        elif isinstance(o, list):
            if key == "neighbours" and o and all(isinstance(v, str) for v in o):
                o[:] = [i for i in (resolve(v, fx, fy) for v in o) if i is not None]
            else:
                for v in o:
                    walk(v, fx, fy)

    for e in ents:
        fx, fy = _pos(e["position"])
        walk({k: v for k, v in e.items() if k != "position"}, fx, fy)
    for sch in bp.get("schedules") or []:
        locos = sch.get("locomotives") or []
        if locos and all(isinstance(v, str) for v in locos):
            sch["locomotives"] = [i for i in (resolve(v, min_x, min_y) for v in locos) if i is not None]
    dx, dy = bp.pop("shift_x", 0) or 0, bp.pop("shift_y", 0) or 0
    if dx or dy:
        for e in ents:
            e["position"]["x"] += dx
            e["position"]["y"] += dy
    stats["converted"] = stats.get("converted", 0) + 1
    return obj
