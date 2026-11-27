"""Pipeline stages operating on the SQLite catalogue."""
from __future__ import annotations

import json
import shutil
from collections import Counter, defaultdict
from pathlib import Path

from .analyzers.analyze import analyze
from .classifiers.classify import classify
from .collectors.base import now_iso
from .config import Paths
from .parsers.books import build_tree, count_books, iter_leaves
from .parsers.codec import DecodeError, Limits, decode, encode
from .parsers.normalize import canonical, cosine, h_norm, h_pose, h_shift, pattern_features
from .parsers.versions import GameVersion
from .storage.db import connect, jdump, pack, row_to_dict, upsert_fts
from .validators.game import verify_import
from .validators.static import schema_check, static_check

VALID = ("STATIC_VALID", "GAME_IMPORT_VERIFIED", "SIMULATION_VERIFIED")
STAGES = ("DECODED", "SCHEMA_VALID", "STATIC_VALID", "GAME_IMPORT_VERIFIED", "SIMULATION_VERIFIED")


def edition_of(family: str, dlc: list, mods: list) -> str:
    if family != "2.x":
        return "legacy"
    if mods:
        return "modded"
    return "space-age" if dlc else "vanilla"


def analysis_columns(a) -> dict:
    return {"game_version": a.game_version, "version_family": a.version_family,
            "edition": edition_of(a.version_family, a.dlc_required, a.mods_required),
            "dlc_required": jdump(a.dlc_required), "mods_required": jdump(a.mods_required),
            "unknown_names": jdump(a.unknown_names), "products": jdump(a.products), "recipes": jdump(a.recipes),
            "machines": jdump(a.machines), "belts": jdump(a.belts), "inserters": jdump(a.inserters),
            "modules": jdump(a.modules), "beacons": jdump(a.beacons), "qualities": jdump(a.qualities),
            "technologies": jdump(a.technologies), "entities": jdump(a.entities), "entity_count": a.entity_count,
            "tile_count": a.tile_count, "width": a.width, "height": a.height, "bbox_area": a.bbox_area,
            "occupied_area": a.occupied_area, "build_items": jdump(a.build_items),
            "theoretical_output": jdump(a.theoretical_output_per_min),
            "theoretical_input": jdump(a.theoretical_input_per_min), "throughput_notes": jdump(a.throughput_notes),
            "estimated_power_kw": a.estimated_power_kw, "wire_count": a.wire_count, "has_trains": int(a.has_trains),
            "has_schedules": int(a.has_schedules)}


def update_analysis(con, bp_id: str, a):
    cols = analysis_columns(a)
    con.execute(f"UPDATE blueprints SET {', '.join(k + '=?' for k in cols)} WHERE id=?", (*cols.values(), bp_id))


def iter_raw(paths: Paths):
    for base in (paths.raw_public, paths.raw_local):
        if not base.exists():
            continue
        for f in sorted(base.glob("*/strings.jsonl")):
            for line in f.open(encoding="utf-8"):
                line = line.strip()
                if line:
                    yield json.loads(line)


def register_sources(con, sources, results: dict | None = None):
    for s in sources:
        r = (results or {}).get(s.id, {})
        con.execute("""INSERT INTO sources(source_id,kind,grp,url,license,redistributable,notes,last_status,last_message,
                       last_run,revision) VALUES(?,?,?,?,?,?,?,?,?,?,?)
                       ON CONFLICT(source_id) DO UPDATE SET kind=excluded.kind, grp=excluded.grp, url=excluded.url,
                       license=excluded.license, redistributable=excluded.redistributable, notes=excluded.notes,
                       last_status=COALESCE(excluded.last_status, sources.last_status),
                       last_message=COALESCE(excluded.last_message, sources.last_message),
                       last_run=COALESCE(excluded.last_run, sources.last_run),
                       revision=COALESCE(excluded.revision, sources.revision)""",
                    (s.id, s.kind, s.group, s.url, s.license, int(s.redistributable), s.notes, r.get("status"),
                     r.get("message"), now_iso() if r else None, r.get("revision")))
    con.commit()


def analyze_all(paths: Paths, limits: Limits = Limits(), log=print, force: bool = False) -> dict:
    con = connect(paths.db)
    done = {r[0] for r in con.execute("SELECT raw_id FROM raw_strings")} if not force else set()
    stats = Counter()
    qpub = paths.quarantine / "decode_failures.jsonl"
    qloc = paths.root / ".local" / "quarantine" / "decode_failures.jsonl"
    for rec in iter_raw(paths):
        rid = rec["raw_id"]
        if rid in done:
            stats["raw_skipped_already_analyzed"] += 1
            continue
        stats["raw_processed"] += 1
        s = rec["string"]
        base = (rid, rec["source_id"], rec["origin_path"], rec.get("origin_url"), jdump(rec.get("book_path") or []),
                rec.get("author"), rec.get("author_source"), rec["license"], int(rec["redistributable"]),
                rec["collected_at"])
        try:
            obj = decode(s, limits)
        except DecodeError as e:
            stats["decode_failed"] += 1
            con.execute("INSERT OR REPLACE INTO raw_strings VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                        base + (None, 0, e.stage, str(e)[:500], 0, 0, 0, None, len(s)))
            q = qpub if rec["redistributable"] else qloc
            q.parent.mkdir(parents=True, exist_ok=True)
            with q.open("a", encoding="utf-8") as fh:
                fh.write(json.dumps({"raw_id": rid, "source_id": rec["source_id"], "origin_path": rec["origin_path"],
                                     "stage": e.stage, "error": str(e)[:500],
                                     "string": s if rec["redistributable"] else None}, ensure_ascii=False) + "\n")
            continue
        kind = next(k for k in ("blueprint", "blueprint_book", "upgrade_planner", "deconstruction_planner") if k in obj)
        top_ver = GameVersion.from_int(obj[kind].get("version"))
        leaves = list(iter_leaves(obj))
        n_bp = n_pl = 0
        refs = {}
        for leaf in leaves:
            if leaf.kind != "blueprint":
                n_pl += 1
                continue
            n_bp += 1
            body = leaf.body
            ver = GameVersion.from_int(body.get("version") or leaf.inherited_version)
            hn = h_norm(body, ver)
            bp_id = "bp-" + hn[:20]
            refs[id(leaf.body)] = bp_id
            book_path = (rec.get("book_path") or []) + leaf.path
            exists = con.execute("SELECT 1 FROM blueprints WHERE id=?", (bp_id,)).fetchone()
            if not exists:
                stats["blueprints_new"] += 1
                ingest_blueprint(con, bp_id, body, ver, leaf, s if kind == "blueprint" else None, hn, rec, book_path)
            else:
                stats["blueprints_seen_again"] += 1
                if rec["redistributable"]:
                    con.execute("UPDATE blueprints SET redistributable=1 WHERE id=?", (bp_id,))
            con.execute("INSERT OR IGNORE INTO occurrences VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
                        (bp_id, rid, rec["source_id"], rec.get("origin_url"), rec["origin_path"],
                         " / ".join(book_path), jdump(leaf.index_path), body.get("label"), rec.get("author"),
                         rec.get("author_source"), rec["license"], int(rec["redistributable"]), rec["collected_at"]))
            lic = json.loads(con.execute("SELECT licenses FROM blueprints WHERE id=?", (bp_id,)).fetchone()[0] or "[]")
            if rec["license"] not in lic:
                con.execute("UPDATE blueprints SET licenses=? WHERE id=?", (jdump(sorted(lic + [rec["license"]])), bp_id))
            upsert_fts(con, bp_id)
        tree = build_tree(obj, lambda lf: refs.get(id(lf.body)))
        con.execute("INSERT OR REPLACE INTO books VALUES(?,?)", (rid, jdump(tree)))
        con.execute("INSERT OR REPLACE INTO raw_strings VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                    base + (kind, 1, None, None, n_bp, count_books(obj), n_pl, str(top_ver) if top_ver else None, len(s)))
        stats["planners_skipped"] += n_pl
        if stats["raw_processed"] % 100 == 0:
            con.commit()
            log(f"  analyzed {stats['raw_processed']} raw strings ({stats['blueprints_new']} new blueprints)")
    con.commit()
    return dict(stats)


def ingest_blueprint(con, bp_id, body, ver, leaf, original_string, hn, rec, book_path):
    a = analyze(body, ver)
    text = " ".join([body.get("label") or "", body.get("description") or "", " ".join(book_path),
                     rec.get("extra", {}).get("file_name") or ""])
    primary, cats, reasons = classify(a, text)
    if original_string is None:
        b2 = dict(body)
        if "version" not in b2 and leaf.inherited_version:
            b2["version"] = leaf.inherited_version
        original_string = encode({"blueprint": b2})
    hs = h_shift(body, ver)
    hp = h_pose(body, ver)
    feats = pattern_features(body, ver, a.width, a.height)
    edition = edition_of(a.version_family, a.dlc_required, a.mods_required)
    generated = 1 if rec["source_id"].startswith("generated") else 0
    con.execute("""INSERT INTO blueprints(id,label,description,game_version,version_int,version_family,edition,dlc_required,
        mods_required,unknown_names,products,recipes,machines,belts,inserters,modules,beacons,qualities,technologies,
        entities,entity_count,tile_count,width,height,bbox_area,occupied_area,build_items,theoretical_output,
        theoretical_input,throughput_kind,measured_output,throughput_notes,estimated_power_kw,wire_count,has_trains,
        has_schedules,primary_category,categories,category_reasons,status,failed_stage,h_norm,h_shift,h_pose,features,
        duplicate_of,redistributable,licenses,generated,string,normalized,first_seen)
        VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)""",
                (bp_id, body.get("label"), body.get("description"), a.game_version, ver.to_int() if ver else None,
                 a.version_family, edition, jdump(a.dlc_required), jdump(a.mods_required), jdump(a.unknown_names),
                 jdump(a.products), jdump(a.recipes), jdump(a.machines), jdump(a.belts), jdump(a.inserters),
                 jdump(a.modules), jdump(a.beacons), jdump(a.qualities), jdump(a.technologies), jdump(a.entities),
                 a.entity_count, a.tile_count, a.width, a.height, a.bbox_area, a.occupied_area, jdump(a.build_items),
                 jdump(a.theoretical_output_per_min), jdump(a.theoretical_input_per_min), "theoretical",
                 jdump(None), jdump(a.throughput_notes), a.estimated_power_kw, a.wire_count, int(a.has_trains),
                 int(a.has_schedules), primary, jdump(cats), jdump(reasons), "DECODED", None, hn, hs, hp,
                 jdump(feats), None, int(rec["redistributable"]), jdump([rec["license"]]), generated,
                 original_string, pack(canonical(body, ver)), rec["collected_at"]))
    con.execute("INSERT OR REPLACE INTO validations VALUES(?,?,?,?,?)",
                (bp_id, "DECODED", "PASS", jdump({"version": a.game_version}), now_iso()))


def _body_of(row) -> tuple[dict, GameVersion | None]:
    obj = decode(row["string"])
    body = obj["blueprint"]
    return body, GameVersion.from_int(body.get("version"))


def validate_all(paths: Paths, game: bool = True, log=print, only_pending: bool = False) -> dict:
    con = connect(paths.db)
    stats = Counter()
    rows = con.execute("SELECT id, string FROM blueprints" + (" WHERE status='DECODED'" if only_pending else "")).fetchall()
    for i, row in enumerate(rows):
        body, ver = _body_of(row)
        a = analyze(body, ver)
        # re-classify with the current rules (text = label, description, every book path / file name)
        occ = con.execute("SELECT book_path, origin_path FROM occurrences WHERE bp_id=?", (row["id"],)).fetchall()
        text = " ".join([body.get("label") or "", body.get("description") or ""] +
                        [f"{o[0]} {Path(o[1]).stem}" for o in occ])
        primary, cats, reasons = classify(a, text)
        update_analysis(con, row["id"], a)
        con.execute("UPDATE blueprints SET primary_category=?, categories=?, category_reasons=? WHERE id=?",
                    (primary, jdump(cats), jdump(reasons), row["id"]))
        upsert_fts(con, row["id"])
        se = schema_check(body)
        con.execute("INSERT OR REPLACE INTO validations VALUES(?,?,?,?,?)",
                    (row["id"], "SCHEMA_VALID", "FAIL" if se else "PASS", jdump({"errors": se}), now_iso()))
        status, failed = "SCHEMA_VALID", None
        if se:
            status, failed = "FAILED", "SCHEMA_VALID"
            con.execute("INSERT OR REPLACE INTO validations VALUES(?,?,?,?,?)",
                        (row["id"], "STATIC_VALID", "SKIPPED", jdump({"reason": "schema failed"}), now_iso()))
        else:
            st = static_check(body, ver, a)
            con.execute("INSERT OR REPLACE INTO validations VALUES(?,?,?,?,?)",
                        (row["id"], "STATIC_VALID", "PASS" if st["ok"] else "FAIL", jdump(st), now_iso()))
            if st["ok"]:
                status = "STATIC_VALID"
            else:
                status, failed = "FAILED", "STATIC_VALID"
        stats[status] += 1
        con.execute("UPDATE blueprints SET status=?, failed_stage=? WHERE id=?", (status, failed, row["id"]))
        if (i + 1) % 500 == 0:
            con.commit()
            log(f"  validated {i + 1}/{len(rows)}")
    con.commit()
    # game import stage
    valid = [r for r in con.execute("SELECT id, string FROM blueprints WHERE status='STATIC_VALID'")]
    res = verify_import({r["id"]: r["string"] for r in valid}) if (game and valid) else {}
    for r in valid:
        g = res.get(r["id"], {"result": "NOT_RUN", "detail": "game stage disabled"})
        if g["result"] == "NOT_RUN":
            prev = con.execute("SELECT result FROM validations WHERE bp_id=? AND stage='GAME_IMPORT_VERIFIED'",
                               (r["id"],)).fetchone()
            if prev and prev[0] in ("PASS", "FAIL"):   # keep results from a real game run
                if prev[0] == "PASS":
                    con.execute("UPDATE blueprints SET status='GAME_IMPORT_VERIFIED' WHERE id=?", (r["id"],))
                else:
                    con.execute("UPDATE blueprints SET status='FAILED', failed_stage='GAME_IMPORT_VERIFIED' "
                                "WHERE id=?", (r["id"],))
                stats["game_" + prev[0] + "_kept"] += 1
                continue
        con.execute("INSERT OR REPLACE INTO validations VALUES(?,?,?,?,?)",
                    (r["id"], "GAME_IMPORT_VERIFIED", g["result"], jdump(g), now_iso()))
        con.execute("INSERT OR REPLACE INTO validations VALUES(?,?,?,?,?)",
                    (r["id"], "SIMULATION_VERIFIED", "NOT_RUN",
                     jdump({"detail": "no simulation harness run in Phase 1"}), now_iso()))
        if g["result"] == "PASS":
            con.execute("UPDATE blueprints SET status='GAME_IMPORT_VERIFIED' WHERE id=?", (r["id"],))
            stats["GAME_IMPORT_VERIFIED"] += 1
        else:
            stats["game_" + g["result"]] += 1
    con.commit()
    return dict(stats)


def deduplicate(paths: Paths, sim_threshold: float = 0.985, log=print) -> dict:
    con = connect(paths.db)
    con.execute("DELETE FROM dedup")
    con.execute("UPDATE blueprints SET duplicate_of=NULL")
    stats = Counter()
    rank = {"GAME_IMPORT_VERIFIED": 0, "SIMULATION_VERIFIED": 0, "STATIC_VALID": 1, "SCHEMA_VALID": 2, "DECODED": 3,
            "FAILED": 4}
    rows = [dict(r) for r in con.execute(
        "SELECT id,status,redistributable,first_seen,h_shift,h_pose,features,version_family,entity_count FROM blueprints")]
    stats["before"] = len(rows)
    # level 1: identical raw strings seen in more than one place
    for raw_id, n in con.execute("SELECT raw_id, COUNT(DISTINCT source_id||origin_path) n FROM occurrences "
                                 "GROUP BY raw_id, bp_id HAVING n>1"):
        stats["L1_raw_string_repeats"] += n - 1
    # level 2: identical normalized JSON = same bp_id; count extra occurrences
    for bp_id, n in con.execute("SELECT bp_id, COUNT(*) FROM occurrences GROUP BY bp_id HAVING COUNT(*)>1"):
        stats["L2_normalized_repeats"] += n - 1
        con.execute("INSERT OR REPLACE INTO dedup VALUES(?,?,?,?,?,?,?)",
                    (bp_id, 2, "normalized-json", bp_id, bp_id, "occurrences-merged", float(n)))
    # level 3: translation-equivalent -> real duplicates (merged, provenance kept)
    groups = defaultdict(list)
    for r in rows:
        groups[r["h_shift"]].append(r)
    for key, g in groups.items():
        if len(g) < 2:
            continue
        g.sort(key=lambda r: (rank.get(r["status"], 9), -r["redistributable"], r["first_seen"] or "", r["id"]))
        canon = g[0]["id"]
        for r in g[1:]:
            con.execute("UPDATE blueprints SET duplicate_of=? WHERE id=?", (canon, r["id"]))
            con.execute("INSERT OR REPLACE INTO dedup VALUES(?,?,?,?,?,?,?)",
                        (r["id"], 3, "translation-invariant", key, canon, "duplicate", 1.0))
            stats["L3_translation_duplicates"] += 1
            if r["redistributable"]:
                con.execute("UPDATE blueprints SET redistributable=1 WHERE id=?", (canon,))
    dup = {r[0] for r in con.execute("SELECT id FROM blueprints WHERE duplicate_of IS NOT NULL")}
    live = [r for r in rows if r["id"] not in dup]
    # level 4: rotation/reflection -> candidates only
    pose = defaultdict(list)
    for r in live:
        pose[r["h_pose"]].append(r["id"])
    for key, ids in pose.items():
        if len(ids) < 2:
            continue
        canon = sorted(ids)[0]
        for i in ids:
            if i != canon:
                con.execute("INSERT OR REPLACE INTO dedup VALUES(?,?,?,?,?,?,?)",
                            (i, 4, "rotation-reflection", key, canon, "similar_candidate", 1.0))
                stats["L4_rotation_reflection_candidates"] += 1
    # level 5: entity/connection pattern similarity (bucketed to keep it ~linear)
    buckets = defaultdict(list)
    for r in live:
        f = json.loads(r["features"])
        hist = f["hist"]
        if r["entity_count"] < 10:
            continue
        top = tuple(sorted(sorted(hist, key=lambda k: -hist[k])[:3]))
        size_b = int(round(2 * __import__("math").log2(max(1, r["entity_count"]))))
        buckets[(top, size_b)].append((r["id"], hist, f["dims"]))
    for key, items in buckets.items():
        if len(items) < 2 or len(items) > 400:
            continue
        for i in range(len(items)):
            for j in range(i + 1, len(items)):
                a, b = items[i], items[j]
                s = cosine(a[1], b[1])
                if s >= sim_threshold and abs(a[2][0] - b[2][0]) <= max(2, 0.1 * a[2][0]) and \
                        abs(a[2][1] - b[2][1]) <= max(2, 0.1 * a[2][1]):
                    con.execute("INSERT OR REPLACE INTO dedup VALUES(?,?,?,?,?,?,?)",
                                (b[0], 5, "entity-pattern-cosine", str(key)[:120], a[0], "similar_candidate", round(s, 4)))
                    stats["L5_pattern_similar_pairs"] += 1
    con.commit()
    stats["after"] = con.execute("SELECT COUNT(*) FROM blueprints WHERE duplicate_of IS NULL").fetchone()[0]
    stats["unique_static_valid"] = con.execute(
        "SELECT COUNT(*) FROM blueprints WHERE duplicate_of IS NULL AND status IN ('STATIC_VALID','GAME_IMPORT_VERIFIED')"
    ).fetchone()[0]
    return dict(stats)


def build_public(paths: Paths) -> dict:
    """Write data/catalog/catalog.sqlite (redistributable rows only) and catalog.json."""
    src = connect(paths.db)
    if paths.public_db.exists():
        paths.public_db.unlink()
    for ext in ("-wal", "-shm"):
        p = Path(str(paths.public_db) + ext)
        if p.exists():
            p.unlink()
    dst = connect(paths.public_db)
    cols = [r[1] for r in src.execute("PRAGMA table_info(blueprints)")]
    pub = src.execute("SELECT * FROM blueprints WHERE redistributable=1").fetchall()
    ids = {r["id"] for r in pub}
    dst.executemany(f"INSERT INTO blueprints({','.join(cols)}) VALUES({','.join('?' * len(cols))})",
                    [tuple(r) for r in pub])
    for table in ("occurrences", "validations", "dedup"):
        tc = [r[1] for r in src.execute(f"PRAGMA table_info({table})")]
        key = "bp_id"
        rows = [tuple(r) for r in src.execute(f"SELECT * FROM {table}") if r[key] in ids
                and (table != "occurrences" or r["redistributable"])]
        dst.executemany(f"INSERT OR REPLACE INTO {table} VALUES({','.join('?' * len(tc))})", rows)
    rows = [tuple(r) for r in src.execute("SELECT * FROM raw_strings WHERE redistributable=1")]
    dst.executemany(f"INSERT OR REPLACE INTO raw_strings VALUES({','.join('?' * 19)})", rows)
    for r in src.execute("SELECT b.* FROM books b JOIN raw_strings r ON r.raw_id=b.raw_id WHERE r.redistributable=1"):
        dst.execute("INSERT OR REPLACE INTO books VALUES(?,?)", tuple(r))
    for r in src.execute("SELECT * FROM sources"):
        dst.execute(f"INSERT OR REPLACE INTO sources VALUES({','.join('?' * 11)})", tuple(r))
    for i in ids:
        upsert_fts(dst, i)
    dst.commit()
    # JSON catalogue (metadata only; strings live in blueprints/ and exports/)
    cat = []
    for r in dst.execute("SELECT * FROM blueprints ORDER BY id"):
        d = row_to_dict(r)
        d.pop("string", None)
        d["occurrences"] = [dict(o) for o in dst.execute(
            "SELECT source_id, origin_url, origin_path, book_path, label, author, author_source, license "
            "FROM occurrences WHERE bp_id=?", (r["id"],))]
        d["validation"] = {v["stage"]: v["result"] for v in dst.execute(
            "SELECT stage, result FROM validations WHERE bp_id=?", (r["id"],))}
        cat.append(d)
    (paths.catalog / "catalog.json").write_text(json.dumps(cat, ensure_ascii=False, indent=0))
    srcs = [dict(r) for r in src.execute("SELECT * FROM sources")]
    (paths.catalog / "sources.json").write_text(json.dumps(srcs, ensure_ascii=False, indent=1))
    dst.execute("VACUUM")
    return {"public_blueprints": len(ids)}


def write_normalized(paths: Paths):
    """data/normalized/<edition>.jsonl.gz: canonical JSON of redistributable, non-duplicate blueprints."""
    import gzip
    from .storage.db import unpack
    con = connect(paths.db)
    paths.normalized.mkdir(parents=True, exist_ok=True)
    for old in paths.normalized.glob("*.jsonl.gz"):
        old.unlink()
    handles = {}
    n = Counter()
    for r in con.execute("SELECT id, edition, normalized FROM blueprints WHERE redistributable=1 AND duplicate_of IS NULL"):
        fh = handles.get(r["edition"])
        if fh is None:
            fh = handles[r["edition"]] = gzip.open(paths.normalized / f"{r['edition']}.jsonl.gz", "wt", encoding="utf-8")
        fh.write(json.dumps({"id": r["id"], "normalized": unpack(r["normalized"])}, ensure_ascii=False,
                            separators=(",", ":")) + "\n")
        n[r["edition"]] += 1
    for fh in handles.values():
        fh.close()
    return dict(n)


def stats(paths: Paths) -> dict:
    con = connect(paths.db)
    one = lambda q, *a: con.execute(q, a).fetchone()[0]
    out = {
        "raw_strings": one("SELECT COUNT(*) FROM raw_strings"),
        "raw_decode_failed": one("SELECT COUNT(*) FROM raw_strings WHERE decoded=0"),
        "blueprints_total_unique_norm": one("SELECT COUNT(*) FROM blueprints"),
        "blueprints_after_dedup": one("SELECT COUNT(*) FROM blueprints WHERE duplicate_of IS NULL"),
        "unique_static_valid": one("SELECT COUNT(*) FROM blueprints WHERE duplicate_of IS NULL AND status IN "
                                   "('STATIC_VALID','GAME_IMPORT_VERIFIED','SIMULATION_VERIFIED')"),
        "unique_static_valid_redistributable": one(
            "SELECT COUNT(*) FROM blueprints WHERE duplicate_of IS NULL AND redistributable=1 AND status IN "
            "('STATIC_VALID','GAME_IMPORT_VERIFIED','SIMULATION_VERIFIED')"),
        "occurrences": one("SELECT COUNT(*) FROM occurrences"),
    }
    out["by_status"] = dict(con.execute("SELECT status, COUNT(*) FROM blueprints WHERE duplicate_of IS NULL GROUP BY status").fetchall())
    out["by_edition_valid"] = dict(con.execute(
        "SELECT edition, COUNT(*) FROM blueprints WHERE duplicate_of IS NULL AND status IN ('STATIC_VALID','GAME_IMPORT_VERIFIED') GROUP BY edition").fetchall())
    out["by_game_version_valid"] = dict(con.execute(
        "SELECT game_version, COUNT(*) FROM blueprints WHERE duplicate_of IS NULL AND status IN ('STATIC_VALID','GAME_IMPORT_VERIFIED') GROUP BY game_version ORDER BY 2 DESC").fetchall())
    out["by_primary_category_valid"] = dict(con.execute(
        "SELECT primary_category, COUNT(*) FROM blueprints WHERE duplicate_of IS NULL AND status IN ('STATIC_VALID','GAME_IMPORT_VERIFIED') GROUP BY primary_category ORDER BY 2 DESC").fetchall())
    cat_counts = Counter()
    for (c,) in con.execute("SELECT categories FROM blueprints WHERE duplicate_of IS NULL AND status IN ('STATIC_VALID','GAME_IMPORT_VERIFIED')"):
        for x in json.loads(c):
            cat_counts[x] += 1
    out["by_category_label_valid"] = dict(cat_counts.most_common())
    out["by_source"] = {r[0]: {"raw": r[1], "decoded": r[2], "blueprints_in_strings": r[3]} for r in con.execute(
        "SELECT source_id, COUNT(*), SUM(decoded), SUM(n_blueprints) FROM raw_strings GROUP BY source_id")}
    for sid, n in con.execute("SELECT o.source_id, COUNT(DISTINCT o.bp_id) FROM occurrences o GROUP BY o.source_id"):
        out["by_source"].setdefault(sid, {})["unique_norm_blueprints"] = n
    for sid, n in con.execute("""SELECT o.source_id, COUNT(DISTINCT b.id) FROM occurrences o JOIN blueprints b ON b.id=o.bp_id
            WHERE b.duplicate_of IS NULL AND b.status IN ('STATIC_VALID','GAME_IMPORT_VERIFIED') GROUP BY o.source_id"""):
        out["by_source"].setdefault(sid, {})["unique_static_valid"] = n
    out["static_fail_reasons"] = Counter()
    for (d,) in con.execute("SELECT v.detail FROM validations v JOIN blueprints b ON b.id=v.bp_id WHERE v.stage='STATIC_VALID' AND v.result='FAIL' AND b.duplicate_of IS NULL"):
        for e in json.loads(d).get("errors", []):
            key = e.split(":")[0].split(" at ")[0]
            key = "collision" if key.startswith("collision") or key.startswith("...") else key
            key = "cannot craft recipe" if "cannot craft" in key else key
            out["static_fail_reasons"][key[:60]] += 1
    out["static_fail_reasons"] = dict(out["static_fail_reasons"].most_common(15))
    out["game_import"] = dict(con.execute("SELECT result, COUNT(*) FROM validations WHERE stage='GAME_IMPORT_VERIFIED' GROUP BY result").fetchall())
    out["dedup"] = dict(con.execute("SELECT method, COUNT(*) FROM dedup GROUP BY method").fetchall())
    return out


def purge_source(paths: Paths, source_id: str) -> dict:
    """Remove one source's raw store, checkpoint and catalogue rows (blueprints seen only there)."""
    con = connect(paths.db)
    out = {}
    for f in (paths.raw_public / source_id / "strings.jsonl", paths.raw_local / source_id / "strings.jsonl",
              paths.state / f"{source_id}.checkpoint.json"):
        if f.exists():
            f.unlink()
            out[str(f.relative_to(paths.root))] = "deleted"
    raw = [r[0] for r in con.execute("SELECT raw_id FROM raw_strings WHERE source_id=?", (source_id,))]
    bps = {r[0] for r in con.execute("SELECT DISTINCT bp_id FROM occurrences WHERE source_id=?", (source_id,))}
    con.execute("DELETE FROM occurrences WHERE source_id=?", (source_id,))
    orphans = [b for b in bps if not con.execute("SELECT 1 FROM occurrences WHERE bp_id=?", (b,)).fetchone()]
    for b in orphans:
        rid = con.execute("SELECT rowid FROM blueprints WHERE id=?", (b,)).fetchone()
        if rid:
            con.execute("DELETE FROM bp_fts WHERE rowid=?", (rid[0],))
        for t, col in (("validations", "bp_id"), ("dedup", "bp_id"), ("blueprints", "id")):
            con.execute(f"DELETE FROM {t} WHERE {col}=?", (b,))
    con.executemany("DELETE FROM books WHERE raw_id=?", [(r,) for r in raw])
    con.execute("DELETE FROM raw_strings WHERE source_id=?", (source_id,))
    con.commit()
    out.update(raw_strings=len(raw), blueprints_removed=len(orphans), blueprints_kept_other_sources=len(bps) - len(orphans))
    return out


def extract_interfaces(paths: Paths, log=print) -> dict:
    """Store belt interfaces (input/output ports) for every blueprint in blueprints.interfaces."""
    from .analyzers.interfaces import extract
    con = connect(paths.db)
    cols = [r[1] for r in con.execute("PRAGMA table_info(blueprints)")]
    if "interfaces" not in cols:
        con.execute("ALTER TABLE blueprints ADD COLUMN interfaces TEXT")
    stats = Counter()
    rows = con.execute("SELECT id, string, label FROM blueprints").fetchall()
    for n, row in enumerate(rows):
        body, ver = _body_of(row)
        occ = con.execute("SELECT book_path, origin_path FROM occurrences WHERE bp_id=?", (row["id"],)).fetchall()
        text = " ".join([row["label"] or ""] + [f"{o[0]} {o[1]}" for o in occ])
        try:
            res = extract(body, ver, analyze(body, ver), text)
        except Exception as e:  # keep going; record the failure
            res = {"error": f"{type(e).__name__}: {e}", "inputs": [], "outputs": []}
            stats["error"] += 1
        con.execute("UPDATE blueprints SET interfaces=? WHERE id=?", (jdump(res), row["id"]))
        ni, no = len(res["inputs"]), len(res["outputs"])
        stats["has_input"] += ni > 0
        stats["has_output"] += no > 0
        stats["has_both"] += ni > 0 and no > 0
        unknown = any(i.isupper() for p in res["inputs"] + res["outputs"] for i in p["items"])
        stats["items_fully_known"] += (ni > 0 and no > 0 and not unknown)
        if (n + 1) % 1000 == 0:
            con.commit()
            log(f"  interfaces {n + 1}/{len(rows)}")
    con.commit()
    stats["total"] = len(rows)
    return dict(stats)
