"""Game-ready blueprint-book export.

Rules
  * Only canonical (non-duplicate), redistributable, STATIC_VALID-or-better blueprints.
  * Editions are never mixed: vanilla 2.x / space-age 2.x / legacy 1.x / generated.
    exports/books/<category>.txt is the vanilla 2.x book; Space Age and legacy books live in
    exports/books/space-age/ and exports/books/legacy/.
  * Legacy (1.x) blueprints are exported unchanged in their original 1.x JSON with a 1.x book
    version, so the game performs its own migration on import.
  * Books larger than MAX_BOOK_BYTES or MAX_BOOK_ITEMS are split into <name>-2.txt, ...
  * Every file written is decoded again and checked against the expected blueprint ids.
"""
from __future__ import annotations

import json
import re
from collections import defaultdict
from pathlib import Path

from ..config import Paths
from ..parsers.books import iter_leaves
from ..parsers.codec import decode, encode
from ..parsers.normalize import h_norm
from ..parsers.versions import EXPORT_VERSION, GameVersion
from ..storage.db import connect

MAX_BOOK_BYTES = 8 * 1024 * 1024   # per exported .txt file
MAX_BOOK_ITEMS = 1000

BOOKS = {
    "starter-base": {"cats": ["starter-base"], "label": "Starter base", "icon": "stone-furnace"},
    "smelting": {"cats": ["smelting"], "label": "Smelting", "icon": "electric-furnace"},
    "circuits": {"cats": ["circuits"], "label": "Circuits", "icon": "electronic-circuit"},
    "oil-processing": {"cats": ["oil-processing"], "label": "Oil processing", "icon": "oil-refinery"},
    "science-packs": {"cats": ["science-packs"], "label": "Science packs", "icon": "lab"},
    "belt-balancers": {"cats": ["belt-balancer"], "label": "Belt balancers", "icon": "splitter"},
    "railway": {"cats": ["railway", "train-station", "rail-junction", "loading-station"], "label": "Railway",
                "icon": "train-stop"},
    "power": {"cats": ["power", "power-solar", "power-nuclear", "power-steam"], "label": "Power", "icon": "solar-panel"},
    "defense": {"cats": ["defense"], "label": "Defense", "icon": "gun-turret"},
    "city-blocks": {"cats": ["city-block"], "label": "City blocks", "icon": "roboport"},
    "megabase": {"cats": ["megabase"], "label": "Megabase", "icon": "rocket-silo"},
    "intermediates": {"cats": ["intermediates", "modules", "rocket"], "label": "Intermediates, modules & rocket",
                      "icon": "engine-unit"},
    "mining": {"cats": ["mining"], "label": "Mining", "icon": "electric-mining-drill"},
    "logistics-and-malls": {"cats": ["robot-logistics", "mall", "main-bus"], "label": "Robot logistics, malls & bus",
                            "icon": "roboport"},
}
LEGACY_BOOK_VERSION = GameVersion(1, 1, 110, 0)


def _icon(name: str, version_major: int) -> list:
    sig = {"type": "item", "name": name}
    return [{"signal": sig, "index": 1}]


def _slug(s: str) -> str:
    return re.sub(r"[^a-zA-Z0-9._-]+", "-", s).strip("-")[:60] or "blueprint"


def _book(label: str, description: str, children: list[dict], version: GameVersion, icon: str) -> dict:
    return {"blueprint_book": {
        "item": "blueprint-book", "label": label, "description": description,
        "icons": _icon(icon, version.major),
        "blueprints": [dict(c, index=i) for i, c in enumerate(children)],
        "active_index": 0, "version": version.to_int()}}


def _child(row) -> dict:
    obj = decode(row["string"])
    bp = obj["blueprint"]
    if not bp.get("label"):
        bp["label"] = (row["primary_category"] or "blueprint") + " " + row["id"][3:11]
    return {"blueprint": bp}


def _chunks(children: list[dict]):
    """Split by item count and by encoded size estimate."""
    cur, size = [], 0
    for c in children:
        n = len(encode(c))  # child compressed alone: an upper bound of its share of the book string
        if cur and (len(cur) >= MAX_BOOK_ITEMS or size + n > MAX_BOOK_BYTES):
            yield cur
            cur, size = [], 0
        cur.append(c)
        size += n
    if cur:
        yield cur


def write_book(path: Path, label: str, description: str, rows: list, version: GameVersion, icon: str,
               report: list):
    children = [_child(r) for r in rows]
    parts = list(_chunks(children)) or []
    written = []
    for i, part in enumerate(parts):
        p = path if i == 0 else path.with_name(f"{path.stem}-{i + 1}{path.suffix}")
        lab = label if len(parts) == 1 else f"{label} ({i + 1}/{len(parts)})"
        s = encode(_book(lab, description, part, version, icon))
        # if the real encoded size still exceeds the limit, halve the part
        if len(s) > MAX_BOOK_BYTES * 1.5 and len(part) > 1:
            raise OverflowError(f"{p.name}: {len(s)} bytes; lower MAX_BOOK_ITEMS")
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(s, encoding="ascii")
        written.append(p)
    # re-decode verification
    expected = [r["id"] for r in rows]
    got = []
    for p in written:
        obj = decode(p.read_text())
        for leaf in iter_leaves(obj):
            body = leaf.body
            got.append("bp-" + h_norm(body, GameVersion.from_int(body.get("version") or leaf.inherited_version))[:20])
    ok = got == expected
    report.append({"file": [str(p) for p in written], "blueprints": len(rows), "redecode_ok": ok,
                   "bytes": sum(p.stat().st_size for p in written)})
    if not ok:
        raise AssertionError(f"re-decode mismatch for {path}")
    return written


REF_MM = (EXPORT_VERSION.major, EXPORT_VERSION.minor)
MIN_NATIVE_ROWS = 5


VERIFIED = ("GAME_IMPORT_VERIFIED", "SIMULATION_VERIFIED")


def _pool(con, include_local: bool, generated: bool = False, verified: bool | None = None) -> dict[str, list]:
    """verified=True: only game-verified; False: only STATIC_VALID (not yet run in-game); None: both."""
    statuses = {True: VERIFIED, False: ("STATIC_VALID",), None: ("STATIC_VALID",) + VERIFIED}[verified]
    q = ("SELECT * FROM blueprints WHERE duplicate_of IS NULL AND "
         f"status IN ({','.join(repr(x) for x in statuses)}) AND generated=?")
    if not include_local:
        q += " AND redistributable=1"
    pools: dict[str, list] = defaultdict(list)
    for r in con.execute(q, (1 if generated else 0,)):
        v = GameVersion.from_int(r["version_int"])
        newer = v is not None and (v.major, v.minor) > REF_MM
        if r["edition"] == "legacy":
            pools["legacy"].append(r)
        elif r["edition"] in ("vanilla", "space-age"):
            pools[("newer-" if newer else "") + r["edition"]].append(r)
    for k in pools:
        pools[k].sort(key=lambda r: ((r["label"] or "~").lower(), r["id"]))
    return pools


def _in(rows, cats):
    return [r for r in rows if set(json.loads(r["categories"])) & set(cats)] if cats else list(rows)


def _book_version(rows, edition: str) -> GameVersion:
    vs = [GameVersion.from_int(r["version_int"]) for r in rows if r["version_int"]]
    vs = [v for v in vs if v]
    if edition == "legacy":
        vs = [v for v in vs if v.major == 1]
        return max(vs) if vs else LEGACY_BOOK_VERSION
    return max(vs + [EXPORT_VERSION])


EDITION_TAG = {"vanilla": "2.0 base game", "legacy": "1.1 format, base game - Factorio 2.x migrates on import",
               "space-age": "2.0 Space Age", "newer-vanilla": "2.1+ base game", "newer-space-age": "2.1+ Space Age"}


def export_books(paths: Paths, categories: list[str] | None = None, master: bool = True,
                 include_local: bool = False) -> list[dict]:
    """Write books. Without include_local only redistributable data is used (exports/books);
    with include_local everything is used and written to .local/exports/books (never committed)."""
    con = connect(paths.db)
    books_dir = (paths.root / ".local" / "exports" / "books") if include_local else paths.exports / "books"
    report: list[dict] = []
    if books_dir.exists():
        for f in books_dir.rglob("*.txt"):
            if categories is None or any(f.stem.startswith(c) for c in categories):
                f.unlink()
    def emit(target: Path, edition: str, label: str, rows, icon: str, level: str):
        if not rows:
            report.append({"file": [str(target)], "blueprints": 0, "edition": edition, "validation": level,
                           "skipped": "no blueprints"})
            return
        lv = ("GAME_IMPORT_VERIFIED (imported by the real game)" if level == "verified"
              else "STATIC_VALID only - NOT yet imported in-game")
        desc = (f"factorio-design-ai Phase 1 | {EDITION_TAG[edition]} | validation: {lv} | "
                f"provenance & licenses: data/catalog/catalog.json")
        tag = EDITION_TAG[edition].split(' -')[0] + ("" if level == "verified" else ", unverified")
        write_book(target, f"{label} [{tag}]", desc, rows, _book_version(rows, edition), icon, report)
        report[-1].update(edition=edition, validation=level)

    def emit_all(base: Path, pools, level: str):
        native = len(pools.get("vanilla", [])) >= MIN_NATIVE_ROWS
        for name, spec in BOOKS.items():
            if categories and name not in categories:
                continue
            # top level: base-game book, single format (2.0-native if enough data, else 1.1)
            top_ed = "vanilla" if native and _in(pools["vanilla"], spec["cats"]) else "legacy"
            emit(base / f"{name}.txt", top_ed, spec["label"], _in(pools[top_ed], spec["cats"]), spec["icon"], level)
            if top_ed == "vanilla":
                emit(base / "legacy-1.1" / f"{name}.txt", "legacy", spec["label"],
                     _in(pools["legacy"], spec["cats"]), spec["icon"], level)
            emit(base / "space-age" / f"{name}.txt", "space-age", spec["label"],
                 _in(pools["space-age"], spec["cats"]), spec["icon"], level)
        if master and not categories:
            top_ed = "vanilla" if native else "legacy"
            emit(base / "vanilla-master-book.txt", top_ed, "Base game master book", pools[top_ed],
                 "blueprint-book", level)
            if top_ed == "vanilla":
                emit(base / "legacy-1.1" / "legacy-master-book.txt", "legacy", "1.1 master book",
                     pools["legacy"], "blueprint-book", level)
            emit(base / "space-age-master-book.txt", "space-age", "Space Age master book", pools["space-age"],
                 "blueprint-book", level)
            for ed in ("newer-vanilla", "newer-space-age"):
                emit(base / "newer-than-2.0" / f"{ed.split('-', 1)[1]}-master-book.txt", ed,
                     f"{ed} master book", pools.get(ed, []), "blueprint-book", level)
            gen = _pool(con, include_local=True, generated=True, verified=(level == "verified"))
            rows = [r for k in gen for r in gen[k]]
            if rows:
                write_book(base / "generated" / "generated-designs.txt", "[generated] factorio-design-ai designs",
                           "Designs generated by this project's code - NOT collected from players. Validation: "
                           + level, rows, _book_version(rows, "vanilla"), "assembling-machine-2", report)
                report[-1].update(edition="generated", validation=level)

    # game-verified designs at the top level, static-only designs kept apart in unverified/
    emit_all(books_dir, _pool(con, include_local, verified=True), "verified")
    emit_all(books_dir / "unverified", _pool(con, include_local, verified=False), "static-only")
    manifest = (paths.root / ".local" / "export_manifest_local.json") if include_local else \
        (paths.reports / "export_manifest.json")
    manifest.write_text(json.dumps(report, indent=1, ensure_ascii=False))
    return report


def export_individual(paths: Paths) -> int:
    """exports/individual/<edition>/<primary>/<label>__<id>.txt and blueprints/<edition>/index.jsonl."""
    con = connect(paths.db)
    base = paths.exports / "individual"
    for f in base.rglob("*.txt"):
        f.unlink()
    lib = paths.blueprints
    for f in lib.glob("*/index.jsonl"):
        f.unlink()
    n = 0
    handles = {}
    rows = con.execute("SELECT * FROM blueprints WHERE duplicate_of IS NULL AND redistributable=1 AND "
                       "status IN ('STATIC_VALID','GAME_IMPORT_VERIFIED','SIMULATION_VERIFIED')").fetchall()
    for r in rows:
        edition = "generated" if r["generated"] else r["edition"]
        p = base / edition / r["primary_category"] / f"{_slug(r['label'] or 'unnamed')}__{r['id']}.txt"
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(r["string"], encoding="ascii")
        occ = con.execute("SELECT source_id, origin_url, author, license FROM occurrences WHERE bp_id=? AND "
                          "redistributable=1 LIMIT 5", (r["id"],)).fetchall()
        fh = handles.get(edition)
        if fh is None:
            (lib / edition).mkdir(parents=True, exist_ok=True)
            fh = handles[edition] = (lib / edition / "index.jsonl").open("w", encoding="utf-8")
        fh.write(json.dumps({"id": r["id"], "label": r["label"], "game_version": r["game_version"],
                             "primary_category": r["primary_category"], "categories": json.loads(r["categories"]),
                             "products": json.loads(r["products"]), "dlc_required": json.loads(r["dlc_required"]),
                             "status": r["status"], "sources": [dict(o) for o in occ],
                             "file": str(p.relative_to(paths.root)), "string": r["string"]},
                            ensure_ascii=False) + "\n")
        n += 1
    for fh in handles.values():
        fh.close()
    return n
