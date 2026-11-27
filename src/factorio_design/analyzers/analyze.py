"""Static analysis of a single blueprint.

Every throughput number produced here is THEORETICAL: it assumes every machine is
always fed and never output-blocked, and is computed from prototype data plus the
modules/beacons placed in the blueprint. It is never a measured rate. Values that
cannot be determined from the blueprint alone are reported as None ("UNKNOWN").
"""
from __future__ import annotations

from collections import Counter, defaultdict
from dataclasses import dataclass, field

from ..gamedata import (BELT_TYPES, CRAFTING_TYPES, DLC_ORIGINS, MACHINE_TYPES, TILE_ITEMS, guess_mods, load,
                        parse_power)
from ..parsers.versions import (NON_BUILDABLE_TILES, GameVersion, migrate_entity_name, migrate_item_name,
                                migrate_recipe_name, recipe_known_elsewhere, legacy_removed_recipe,
                                to_16dir)

QUALITY_MULT = {"normal": 1.0, "uncommon": 1.3, "rare": 1.6, "epic": 1.9, "legendary": 2.5}
SA_TILES_PREFIX = ("space-platform-foundation", "foundation", "artificial-", "overgrowth-", "ice-platform")
PROD_CAP = 3.0  # 2.0 default maximum productivity bonus (+300 %)


@dataclass
class Analysis:
    game_version: str | None
    version_family: str
    entity_count: int
    tile_count: int
    entities: dict
    machines: dict
    belts: dict
    inserters: dict
    modules: dict
    beacons: dict
    qualities: list
    recipes: dict
    products: list
    width: int
    height: int
    bbox_area: int
    occupied_area: int
    build_items: dict
    theoretical_output_per_min: dict | None
    theoretical_input_per_min: dict | None
    throughput_notes: list
    estimated_power_kw: float | None
    technologies: list
    dlc_required: list
    mods_required: list
    unknown_names: list
    wire_count: int
    has_trains: bool
    has_schedules: bool
    extras: dict = field(default_factory=dict)
    accepted_unknowns: list = field(default_factory=list)
    removed_recipes: list = field(default_factory=list)

    def to_dict(self) -> dict:
        return dict(self.__dict__)


def _requests(e: dict, version: GameVersion | None) -> list[tuple[str, str, int]]:
    """Item requests (modules, fuel, ...) as (item, quality, count)."""
    items = e.get("items")
    out = []
    if isinstance(items, dict):  # 1.x: {"speed-module": 2}
        for k, v in items.items():
            out.append((migrate_item_name(k, version), "normal", int(v or 0)))
    elif isinstance(items, list):  # 2.x
        for it in items:
            if not isinstance(it, dict):
                continue
            ident = it.get("id") or {}
            name = ident.get("name")
            q = ident.get("quality", "normal")
            inv = (it.get("items") or {}).get("in_inventory") or []
            n = sum(int(s.get("count", 1)) for s in inv if isinstance(s, dict)) if inv else int(it.get("count", 1) or 1)
            if name:
                out.append((name, q, n))
    return out


def _collect_qualities(o, out: set, depth: int = 0):
    if depth > 12:
        return
    if isinstance(o, dict):
        q = o.get("quality")
        if isinstance(q, str):
            out.add(q)
        for v in o.values():
            if isinstance(v, (dict, list)):
                _collect_qualities(v, out, depth + 1)
    elif isinstance(o, list):
        for v in o:
            _collect_qualities(v, out, depth + 1)


def _nested_names(o, out: set, depth: int = 0):
    """Names referenced inside an entity (signals, filters, requests, conditions)."""
    if depth > 12:
        return
    if isinstance(o, dict):
        n = o.get("name")
        if isinstance(n, str) and depth > 0:
            out.add(n)
        for k, v in o.items():
            if isinstance(v, (dict, list)):
                _nested_names(v, out, depth + 1)
    elif isinstance(o, list):
        for v in o:
            _nested_names(v, out, depth + 1)


def _results(recipe: dict) -> list[tuple[str, float]]:
    out = []
    for r in recipe.get("results", []):
        if not isinstance(r, dict):
            continue
        amt = r.get("amount")
        if amt is None:
            amt = (float(r.get("amount_min", 0)) + float(r.get("amount_max", 0))) / 2.0
        out.append((r.get("name"), float(amt) * float(r.get("probability", 1.0))))
    return out


def analyze(body: dict, version: GameVersion | None) -> Analysis:
    gd = load()
    ents = body.get("entities") or []
    tiles = body.get("tiles") or []
    names = [migrate_entity_name(e.get("name", ""), version) for e in ents]
    cnt = Counter(names)
    unknown = sorted({n for n in cnt if n not in gd.entities})

    def by_types(types):
        return {n: c for n, c in sorted(cnt.items()) if gd.entities.get(n, {}).get("type") in types}

    machines = by_types(MACHINE_TYPES)
    belts = by_types(BELT_TYPES)
    inserters = by_types({"inserter"})
    qualities = set()
    recipes = Counter()
    modules = Counter()
    build = Counter()
    dlc = set()

    # geometry
    fps = []
    occupied = set()
    for e, n in zip(ents, names):
        p = e.get("position") or {}
        x, y = float(p.get("x", 0)), float(p.get("y", 0))
        d16 = to_16dir(e.get("direction", 0), version)
        w, h = gd.size(n, d16)
        x1, y1 = x - w / 2, y - h / 2
        fps.append((x1, y1, x1 + w, y1 + h))
        tx, ty = round(x1), round(y1)
        for i in range(w):
            for j in range(h):
                occupied.add((tx + i, ty + j))
        build[gd.item_for_entity(n)] += 1
        q = e.get("quality")
        if q:
            qualities.add(q)
        if e.get("recipe"):
            recipes[migrate_recipe_name(e["recipe"], version)] += 1
            if e.get("recipe_quality"):
                qualities.add(e["recipe_quality"])
        for item, iq, c in _requests(e, version):
            build[item] += c
            qualities.add(iq)
            if gd.items.get(item, {}).get("type") == "module":
                modules[item if iq == "normal" else f"{item}@{iq}"] += c
        o = gd.origin("entity", n)
        if o in DLC_ORIGINS:
            dlc.add(o)
    accepted = []
    for t in tiles:
        tn = t.get("name", "")
        build[TILE_ITEMS.get(tn, tn)] += 1
        p = t.get("position") or {}
        fps.append((float(p.get("x", 0)), float(p.get("y", 0)), float(p.get("x", 0)) + 1, float(p.get("y", 0)) + 1))
        if tn.startswith(SA_TILES_PREFIX):
            dlc.add("space-age")
        if tn not in gd.tiles and tn not in TILE_ITEMS:
            if tn in NON_BUILDABLE_TILES:
                accepted.append(f"tile:{tn}: non-buildable tile (map-editor blueprint)")
            else:
                unknown.append("tile:" + tn)
    removed = []
    for r in recipes:
        if legacy_removed_recipe(r, version):
            removed.append(r)
            continue
        if r not in gd.recipes:
            why = recipe_known_elsewhere(r, version)
            if why:
                accepted.append(f"recipe:{r}: {why}")
            else:
                unknown.append("recipe:" + r)
        elif gd.recipes[r].get("origin") in DLC_ORIGINS:
            dlc.add(gd.recipes[r]["origin"])
    for m in modules:
        base = m.split("@")[0]
        if base not in gd.items:
            unknown.append("item:" + base)
        elif gd.items[base].get("origin") in DLC_ORIGINS:
            dlc.add(gd.items[base]["origin"])
    for e in ents:  # quality can also appear inside filters / combinator signals / requests
        _collect_qualities(e, qualities)
    refs = set()
    for e in ents:
        _nested_names(e, refs)
    for sch in body.get("schedules") or []:
        _nested_names(sch, refs, 1)
    known = (gd.entities.keys() | gd.items.keys() | gd.fluids | gd.virtual_signals | gd.recipes.keys()
             | gd.qualities.keys() | gd.tiles)
    for n in refs:
        m = migrate_item_name(n, version)
        if m not in known and n not in known and not n.startswith("parameter-"):
            unknown.append("signal:" + n)
    qualities.discard(None)
    if qualities - {"normal"}:
        dlc.add("quality")
    unknown = sorted(set(unknown))

    if fps:
        minx = min(f[0] for f in fps); miny = min(f[1] for f in fps)
        maxx = max(f[2] for f in fps); maxy = max(f[3] for f in fps)
        width, height = round(maxx - minx), round(maxy - miny)
    else:
        width = height = 0

    # beacons -> per-machine effect
    beacon_list = []
    beacons = Counter()
    for e, n, fp in zip(ents, names, fps):
        if gd.entities.get(n, {}).get("type") == "beacon":
            beacons[n] += 1
            eff = defaultdict(float)
            for item, iq, c in _requests(e, version):
                me = (gd.items.get(item) or {}).get("effect") or {}
                for k, v in me.items():
                    mult = QUALITY_MULT.get(iq, 1.0) if v > 0 else 1.0
                    eff[k] += float(v) * mult * c
            proto = gd.entities.get(n, {})
            dist = float(proto.get("supply_area_distance", 3))
            beacon_list.append(((fp[0] - dist, fp[1] - dist, fp[2] + dist, fp[3] + dist), dict(eff), proto))

    notes = []
    out_rate = Counter()
    in_rate = Counter()
    power = 0.0
    power_known = False
    unknown_rate = False
    legacy = version is not None and version.major < 2
    if legacy:
        notes.append("1.x blueprint: rates computed with 2.0 prototype values after name migration (approximate)")
    grid = defaultdict(list)
    for bi, (area, _, _) in enumerate(beacon_list):
        for gx in range(int(area[0] // 8), int(area[2] // 8) + 1):
            for gy in range(int(area[1] // 8), int(area[3] // 8) + 1):
                grid[(gx, gy)].append(bi)

    for e, n, fp in zip(ents, names, fps):
        proto = gd.entities.get(n)
        if not proto:
            continue
        typ = proto.get("type")
        eff = defaultdict(float)
        for item, iq, c in _requests(e, version):
            me = (gd.items.get(item) or {}).get("effect") or {}
            for k, v in me.items():
                eff[k] += float(v) * (QUALITY_MULT.get(iq, 1.0) if v > 0 else 1.0) * c
        if beacon_list and typ in CRAFTING_TYPES | {"mining-drill", "lab"}:
            hits = set()
            for gx in range(int(fp[0] // 8), int(fp[2] // 8) + 1):
                for gy in range(int(fp[1] // 8), int(fp[3] // 8) + 1):
                    hits.update(grid.get((gx, gy), ()))
            inside = [beacon_list[i] for i in hits
                      if not (fp[2] <= beacon_list[i][0][0] or fp[0] >= beacon_list[i][0][2]
                              or fp[3] <= beacon_list[i][0][1] or fp[1] >= beacon_list[i][0][3])]
            if inside:
                nb = len(inside)
                for _, beff, bproto in inside:
                    de = 0.5 if legacy else float(bproto.get("distribution_effectivity", 1.5))
                    prof = bproto.get("profile") or [1.0]
                    pf = 1.0 if legacy else float(prof[min(nb, len(prof)) - 1])
                    for k, v in beff.items():
                        eff[k] += v * de * pf
        kw = parse_power(proto.get("energy_usage"))
        if kw and (proto.get("energy_source") or {}).get("type") == "electric":
            power += kw * max(0.2, 1 + eff.get("consumption", 0.0))
            power_known = True
        if typ not in CRAFTING_TYPES:
            if typ == "mining-drill":
                unknown_rate = True
            continue
        rname = migrate_recipe_name(e.get("recipe"), version) if e.get("recipe") else proto.get("fixed_recipe")
        if not rname:
            unknown_rate = True  # furnaces pick their recipe at runtime
            continue
        rec = gd.recipes.get(rname)
        if not rec:
            unknown_rate = True
            continue
        q = e.get("quality", "normal")
        speed = float(proto.get("crafting_speed", 1.0)) * QUALITY_MULT.get(q, 1.0)
        speed *= max(0.2, 1 + eff.get("speed", 0.0))
        prod = min(PROD_CAP, max(0.0, eff.get("productivity", 0.0))) if rec.get("allow_productivity") else 0.0
        crafts_per_min = 60.0 * speed / max(1e-9, float(rec.get("energy", 0.5)))
        for item, amt in _results(rec):
            out_rate[item] += crafts_per_min * amt * (1 + prod)
        for ing in rec.get("ingredients", []):
            if isinstance(ing, dict):
                in_rate[ing.get("name")] += crafts_per_min * float(ing.get("amount", 0))

    produced_out, produced_in = None, None
    if out_rate or in_rate:
        net = Counter()
        for k, v in out_rate.items():
            net[k] += v
        for k, v in in_rate.items():
            net[k] -= v
        produced_out = {k: round(v, 4) for k, v in sorted(net.items()) if v > 1e-6}
        produced_in = {k: round(-v, 4) for k, v in sorted(net.items()) if v < -1e-6}
        notes.append("theoretical: all machines at 100 % uptime, unlimited input, no output blocking")
    if unknown_rate:
        notes.append("some machines have runtime-determined recipes/resources (furnaces, drills): their rates are UNKNOWN")
    if beacon_list:
        notes.append("beacon effects applied with 2.0 profile; beacon quality ignored" if not legacy
                     else "beacon effects applied with 1.x rule (0.5 effectivity, no profile)")

    products = sorted({item for r in recipes if r in gd.recipes for item, _ in _results(gd.recipes[r])})

    techs = set()
    producing = {}
    for rn, r in gd.recipes.items():
        if rn.endswith("-recycling"):
            continue
        for item, _ in _results(r):
            producing.setdefault(item, []).append(rn)
    for r in recipes:
        techs.update(gd.recipe_unlocked_by.get(r, []))
    for item in build:
        for rn in producing.get(item, [])[:3]:
            techs.update(gd.recipe_unlocked_by.get(rn, []))

    wires = body.get("wires")
    wire_count = len(wires) if isinstance(wires, list) else sum(
        sum(len(v) for c in (e.get("connections") or {}).values() if isinstance(c, dict) for v in c.values())
        for e in ents) // 2
    has_trains = any(gd.entities.get(n, {}).get("type") in ("locomotive", "cargo-wagon", "fluid-wagon", "artillery-wagon")
                     for n in cnt)
    return Analysis(
        game_version=str(version) if version else None,
        version_family=version.family if version else "unknown",
        entity_count=len(ents), tile_count=len(tiles), entities=dict(sorted(cnt.items())),
        machines=machines, belts=belts, inserters=inserters, modules=dict(sorted(modules.items())),
        beacons=dict(beacons), qualities=sorted(qualities), recipes=dict(sorted(recipes.items())),
        products=products, width=width, height=height, bbox_area=width * height, occupied_area=len(occupied),
        build_items=dict(sorted(build.items())), theoretical_output_per_min=produced_out,
        theoretical_input_per_min=produced_in, throughput_notes=notes,
        estimated_power_kw=round(power, 3) if power_known else None,
        technologies=sorted(techs), dlc_required=sorted(dlc),
        mods_required=guess_mods(unknown), unknown_names=unknown,
        wire_count=wire_count, has_trains=has_trains, has_schedules=bool(body.get("schedules")),
        extras={"snap_to_grid": body.get("snap-to-grid"), "absolute_snapping": body.get("absolute-snapping")},
        accepted_unknowns=accepted, removed_recipes=removed,
    )
