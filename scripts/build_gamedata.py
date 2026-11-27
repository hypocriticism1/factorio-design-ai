#!/usr/bin/env python3
"""Build the trimmed game-data reference used by the static validator and analyzer.

Inputs (cloned by `factorio-design collect --source github`, cache under .cache/git):
  * FactoryGameFan/factorio-blueprint-editor  packages/exporter/data/output/data.json
    (MIT-licensed exporter; prototype dump of Factorio 2.0.77 with Space Age enabled)
  * adelaett/automated-factorio  data/space-age.json  (full data.raw dump; used ONLY for
    the `technology` prototypes, which the FBE dump does not contain)

The prototype values themselves are game data (c) Wube Software. We keep only the
minimal numeric/structural fields needed for validation and analysis.

Output: src/factorio_design/data/gamedata-2.0.json
"""
from __future__ import annotations

import json
import math
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FBE = ROOT / ".cache/git/FactoryGameFan_factorio-blueprint-editor/packages/exporter/data/output/data.json"
RAW = ROOT / ".cache/git/adelaett_automated-factorio/data/space-age.json"
OUT = ROOT / "src/factorio_design/data/gamedata-2.0.json"

MOD_PREFIXES = ("__base__", "__core__", "__space-age__", "__quality__", "__elevated-rails__")


def origin_of(proto: dict) -> str:
    """Guess which mod defines a prototype from its asset paths."""
    blob = json.dumps({k: proto.get(k) for k in ("icon", "icons")}, default=str)
    for pref in ("__space-age__", "__quality__", "__elevated-rails__"):
        if pref in blob:
            return pref.strip("_")
    return "base"


def tile_size(proto: dict) -> list[int] | None:
    if "tile_width" in proto and "tile_height" in proto:
        return [int(proto["tile_width"]), int(proto["tile_height"])]
    cb = proto.get("collision_box")
    if not cb or not isinstance(cb, list):
        return None
    (x1, y1), (x2, y2) = cb
    return [max(1, math.ceil(x2 - x1 - 0.01)), max(1, math.ceil(y2 - y1 - 0.01))]


def maybe(v):
    if isinstance(v, str):
        try:
            return json.loads(v.replace("'", '"').replace("True", "true").replace("False", "false"))
        except Exception:
            return v
    return v


def main() -> int:
    if not FBE.exists():
        print(f"missing {FBE}; run `factorio-design collect --source github` first", file=sys.stderr)
        return 1
    d = json.loads(FBE.read_text())
    out: dict = {"_meta": {
        "game_version": "2.0.77",
        "mods_enabled": ["base", "space-age", "quality", "elevated-rails"],
        "source": "FactoryGameFan/factorio-blueprint-editor exporter data.json (+ adelaett/automated-factorio technologies)",
        "note": "Prototype values (c) Wube Software. Dump taken with Space Age enabled; a few vanilla-only recipe values differ.",
    }, "entities": {}, "items": {}, "fluids": sorted(d["fluids"]), "recipes": {}, "technologies": {},
        "qualities": {}, "tiles": sorted(d["tiles"]), "virtual_signals": sorted(d.get("signals", {}))}

    keep_e = ("type", "crafting_speed", "crafting_categories", "energy_usage", "mining_speed", "module_slots",
              "allowed_effects", "supply_area_distance", "distribution_effectivity", "profile", "speed",
              "fixed_recipe", "next_upgrade", "max_distance", "resource_categories", "energy_source",
              "production", "max_power_output", "power_production", "researching_speed", "effect_receiver")
    for name, e in d["entities"].items():
        rec = {k: maybe(e[k]) for k in keep_e if k in e}
        if isinstance(rec.get("energy_source"), dict):
            rec["energy_source"] = {"type": rec["energy_source"].get("type")}
        elif "energy_source" in rec:
            rec["energy_source"] = {"type": "UNKNOWN"}
        rec["collision_box"] = e.get("collision_box")
        rec["size"] = tile_size(e)
        rec["origin"] = origin_of(e)
        m = e.get("minable")
        if isinstance(m, dict):
            rec["minable_result"] = m.get("result")
        rec["flags"] = e.get("flags", [])
        out["entities"][name] = rec

    for name, it in d["items"].items():
        rec = {"type": it.get("type"), "origin": origin_of(it), "stack_size": it.get("stack_size"),
               "place_result": it.get("place_result"), "subgroup": it.get("subgroup")}
        if it.get("type") == "module":
            rec["effect"] = maybe(it.get("effect"))
            rec["category"] = it.get("category")
        out["items"][name] = rec

    for name, r in d["recipes"].items():
        ing = maybe(r.get("ingredients", []))
        res = maybe(r.get("results", []))
        out["recipes"][name] = {
            "categories": r.get("categories") or [r.get("category", "crafting")],
            "energy": r.get("energy_required", 0.5),
            "ingredients": ing if isinstance(ing, list) else [],
            "results": res if isinstance(res, list) else [],
            "allow_productivity": bool(r.get("allow_productivity", False)),
            "origin": origin_of(r) if (r.get("icon") or r.get("icons")) else None,
        }
    for name, q in d.get("qualities", {}).items():
        out["qualities"][name] = {"level": q.get("level"), "origin": origin_of(q)}

    if RAW.exists():
        raw = json.loads(RAW.read_text())
        for name, t in raw.get("technology", {}).items():
            unlocks = [e["recipe"] for e in t.get("effects", []) if isinstance(e, dict) and e.get("type") == "unlock-recipe"]
            out["technologies"][name] = {"unlocks": unlocks, "prerequisites": t.get("prerequisites", []),
                                         "origin": origin_of(t)}
        # recipes absent from the FBE dump (e.g. molten-iron, wood-processing, loaders)
        for name, r in raw.get("recipe", {}).items():
            if name in out["recipes"]:
                continue
            cats = r.get("categories") or [r.get("category", "crafting")]
            out["recipes"][name] = {"categories": cats, "energy": r.get("energy_required", 0.5),
                                    "ingredients": r.get("ingredients", []), "results": r.get("results", []),
                                    "allow_productivity": bool(r.get("allow_productivity", False)),
                                    "origin": origin_of(r) if (r.get("icon") or r.get("icons")) else None,
                                    "from": "data.raw"}
    # recipe origin fallback: if recipe produces an item whose origin is known
    for name, r in out["recipes"].items():
        if r["origin"] is None:
            o = "base"
            for res in r["results"]:
                io = out["items"].get(res.get("name"), {}).get("origin")
                if io and io != "base":
                    o = io
            r["origin"] = o
    if RAW.exists():
        # The FBE dump truncates crafting_categories (e.g. AM2 lists 3 of 13 categories) and recipe
        # categories; data.raw is authoritative for both.
        for t in ("assembling-machine", "furnace", "rocket-silo"):
            for name, e in raw.get(t, {}).items():
                if name in out["entities"] and e.get("crafting_categories"):
                    out["entities"][name]["crafting_categories"] = sorted(e["crafting_categories"])
        for name, r in raw.get("recipe", {}).items():
            if name in out["recipes"]:
                cats = [r.get("category") or "crafting"] + list(r.get("additional_categories") or [])
                out["recipes"][name]["categories"] = cats
    # Manual corrections where icon paths do not reveal the defining mod.
    out["entities"]["recycler"]["origin"] = "quality"
    for name, r in out["recipes"].items():
        if name.endswith("-recycling"):
            r["origin"] = "quality"
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(json.dumps(out, ensure_ascii=False, separators=(",", ":"), sort_keys=True))
    print(f"wrote {OUT} ({OUT.stat().st_size/1e6:.2f} MB): {len(out['entities'])} entities, "
          f"{len(out['items'])} items, {len(out['recipes'])} recipes, {len(out['technologies'])} technologies")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
