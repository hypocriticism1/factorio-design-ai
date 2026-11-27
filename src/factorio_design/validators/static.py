"""Schema and static validation stages.

Stage results are recorded independently:
  DECODED       - exchange string decoded (done by the parser)
  SCHEMA_VALID  - JSON structure matches the blueprint format
  STATIC_VALID  - names/recipes/coordinates/directions/collisions/version/DLC/mod checks
                  pass against the 2.0.77 reference data
  GAME_IMPORT_VERIFIED / SIMULATION_VERIFIED - see validators/game.py (needs Factorio)
"""
from __future__ import annotations

import math
from collections import defaultdict

from ..gamedata import CRAFTING_TYPES, OFF_GRID_OK, RAIL_LIKE, load
from ..parsers.versions import (GameVersion, direction_count, migrate_entity_name, migrate_recipe_name,
                                recipe_known_elsewhere, to_16dir)

REF_VERSION = GameVersion(2, 0, 77, 0)
MAX_ISSUES = 25


def _num(v) -> bool:
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v)


def schema_check(body: dict) -> list[str]:
    errs = []
    ents = body.get("entities", [])
    if not isinstance(ents, list):
        return ["entities is not a list"]
    seen = set()
    for i, e in enumerate(ents):
        if not isinstance(e, dict):
            errs.append(f"entity[{i}] is not an object"); continue
        if not isinstance(e.get("name"), str):
            errs.append(f"entity[{i}] has no string name")
        p = e.get("position")
        if not isinstance(p, dict) or not _num(p.get("x")) or not _num(p.get("y")):
            errs.append(f"entity[{i}] has invalid position {p!r}")
        n = e.get("entity_number")
        if n is not None:
            if not isinstance(n, int):
                errs.append(f"entity[{i}] entity_number not int")
            elif n in seen:
                errs.append(f"duplicate entity_number {n}")
            seen.add(n)
        if "direction" in e and not isinstance(e["direction"], int):
            errs.append(f"entity[{i}] direction not int")
        if len(errs) >= MAX_ISSUES:
            break
    tiles = body.get("tiles", [])
    if not isinstance(tiles, list):
        errs.append("tiles is not a list")
    else:
        for i, t in enumerate(tiles[:100000]):
            if not isinstance(t, dict) or not isinstance(t.get("name"), str) or not isinstance(t.get("position"), dict):
                errs.append(f"tile[{i}] malformed"); break
    wires = body.get("wires")
    if wires is not None:
        if not isinstance(wires, list) or any(not (isinstance(w, list) and len(w) == 4 and all(isinstance(x, int) for x in w)) for w in wires):
            errs.append("wires must be a list of 4-int arrays")
        elif seen:
            bad = [w for w in wires if w[0] not in seen or w[2] not in seen]
            if bad:
                errs.append(f"{len(bad)} wires reference missing entity_number")
    if "label" in body and not isinstance(body["label"], str):
        errs.append("label is not a string")
    if "icons" in body and not isinstance(body["icons"], list):
        errs.append("icons is not a list")
    if not ents and not tiles:
        errs.append("blueprint is empty (no entities and no tiles)")
    return errs[:MAX_ISSUES]


def static_check(body: dict, version: GameVersion | None, analysis) -> dict:
    """Return {"ok": bool, "errors": [...], "warnings": [...], "target": str}."""
    gd = load()
    errors, warnings = [], []
    target = f"factorio {REF_VERSION} reference data"
    if version is None:
        errors.append("missing version field")
    elif version.major < 1:
        errors.append(f"unsupported game version {version} (pre-1.0 data format not supported)")
    elif version.major == 1:
        target += " via documented 1.x->2.x rename map (game performs the real migration on import)"
    elif (version.major, version.minor) > (REF_VERSION.major, REF_VERSION.minor) or version > REF_VERSION:
        warnings.append(f"blueprint version {version} newer than reference {REF_VERSION}")

    for r in getattr(analysis, "removed_recipes", []):
        errors.append(f"recipe {r} was removed in 2.x: the game rejects importing this blueprint "
                      "(verified with Factorio 2.1.25)")
    if analysis.unknown_names:
        errors.append("unknown prototypes (mod required or invalid): " + ", ".join(analysis.unknown_names[:15]))

    ndir = direction_count(version)
    occupancy: dict[tuple[int, int], int] = {}
    collisions = 0
    parity = 0
    for i, e in enumerate(body.get("entities") or []):
        name = migrate_entity_name(e.get("name", ""), version)
        proto = gd.entities.get(name)
        d = e.get("direction", 0) or 0
        if not (0 <= d < ndir):
            errors.append(f"{name}: direction {d} out of range for {ndir}-way format")
        if proto is None:
            continue
        typ = proto.get("type")
        if e.get("recipe"):
            r = migrate_recipe_name(e["recipe"], version)
            rec = gd.recipes.get(r)
            if rec is None:
                pass  # reported as unknown, or accepted with a warning below
            elif r.startswith("parameter-"):
                pass  # parametrised blueprint placeholder: any machine may hold it
            elif typ in CRAFTING_TYPES:
                cats = set(proto.get("crafting_categories") or [])
                if cats and not (cats & set(rec.get("categories") or [])):
                    errors.append(f"{name} cannot craft recipe {r} (category {rec.get('categories')})")
            else:
                warnings.append(f"{name} has a recipe but is not a crafting machine")
        if RAIL_LIKE.search(name) or name in OFF_GRID_OK or "placeable-off-grid" in (proto.get("flags") or []):
            continue
        p = e["position"]
        d16 = to_16dir(d, version)
        w, h = gd.size(name, d16)
        x1, y1 = float(p["x"]) - w / 2, float(p["y"]) - h / 2
        if abs(x1 - round(x1)) > 1e-6 or abs(y1 - round(y1)) > 1e-6:
            parity += 1
            continue
        tx, ty = round(x1), round(y1)
        hit = False
        for a in range(w):
            for b in range(h):
                k = (tx + a, ty + b)
                if k in occupancy and not hit:
                    collisions += 1
                    hit = True
                    if collisions <= 5:
                        other = occupancy[k]
                        errors.append(f"collision: {name} at ({p['x']},{p['y']}) overlaps entity #{other}")
                occupancy[k] = i
    if collisions > 5:
        errors.append(f"... {collisions} colliding entities in total")
    if parity:
        warnings.append(f"{parity} entities off the tile grid (the game snaps them on placement)")
    for w in getattr(analysis, "accepted_unknowns", []):
        warnings.append(w)
    if analysis.dlc_required:
        warnings.append("requires Space Age DLC content: " + ", ".join(analysis.dlc_required))
    return {"ok": not errors, "errors": errors[:MAX_ISSUES], "warnings": warnings[:MAX_ISSUES],
            "target": target, "collisions": collisions}
