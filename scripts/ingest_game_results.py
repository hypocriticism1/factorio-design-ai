#!/usr/bin/env python3
"""Load fda-import-check results into the catalogue (GAME_IMPORT_VERIFIED stage).

usage: python3 scripts/ingest_game_results.py <results dir> --game-version 2.1.25 [--mods base]

Result line: id \\t rc \\t kind \\t expected_entities \\t ghosts \\t error
  rc 0  -> PASS (string imported by the real game engine); ghosts/expected recorded as detail
  rc 1  -> FAIL (imported with errors)          rc -1 / LUA_ERROR -> FAIL
Ids not in the catalogue any more (e.g. re-collected source) are reported and skipped.
Book results ("book:<file>") go to reports/game_verify/books.json.
"""
import argparse
import datetime as dt
import glob
import json
import sqlite3
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("results")
    ap.add_argument("--game-version", required=True)
    ap.add_argument("--mods", default="base")
    ap.add_argument("--db", default=str(ROOT / ".local/catalog.sqlite"))
    a = ap.parse_args()
    con = sqlite3.connect(a.db)
    now = dt.datetime.now(dt.timezone.utc).replace(microsecond=0).isoformat()
    seen, books, stats = {}, {}, {"PASS": 0, "FAIL": 0, "missing_in_catalog": 0, "full_build": 0, "partial_build": 0}
    for f in sorted(glob.glob(str(Path(a.results) / "blueprints_*.txt"))):
        for line in open(f, encoding="utf-8", errors="replace"):
            p = line.rstrip("\n").split("\t")
            if len(p) >= 5:
                seen[p[0]] = p
    for i, p in seen.items():
        rid, rc, kind, exp, ghosts = p[:5]
        err = p[5] if len(p) > 5 else ""
        detail = {"import_stack": rc, "kind": kind, "expected_entities": int(exp) if exp.lstrip("-").isdigit() else None,
                  "ghosts_built": int(ghosts) if ghosts.lstrip("-").isdigit() else None, "error": err,
                  "game_version": a.game_version, "mods": a.mods, "results_file": Path(a.results).name}
        if i.startswith("book:"):
            books[i[5:]] = detail
            continue
        if not con.execute("SELECT 1 FROM blueprints WHERE id=?", (i,)).fetchone():
            stats["missing_in_catalog"] += 1
            continue
        result = "PASS" if rc == "0" else "FAIL"
        stats[result] += 1
        if result == "PASS" and detail["expected_entities"] is not None and detail["ghosts_built"] is not None:
            stats["full_build" if detail["ghosts_built"] >= detail["expected_entities"] else "partial_build"] += 1
        con.execute("INSERT OR REPLACE INTO validations VALUES(?,?,?,?,?)",
                    (i, "GAME_IMPORT_VERIFIED", result, json.dumps(detail, ensure_ascii=False), now))
        if result == "PASS":
            con.execute("UPDATE blueprints SET status='GAME_IMPORT_VERIFIED', failed_stage=NULL WHERE id=? AND "
                        "status IN ('STATIC_VALID','GAME_IMPORT_VERIFIED')", (i,))
        else:
            con.execute("UPDATE blueprints SET status='FAILED', failed_stage='GAME_IMPORT_VERIFIED' WHERE id=?", (i,))
    con.commit()
    out = ROOT / "reports" / "game_verify"
    out.mkdir(parents=True, exist_ok=True)
    prev = json.loads((out / "books.json").read_text()) if (out / "books.json").exists() else {}
    prev.update(books)
    (out / "books.json").write_text(json.dumps(prev, indent=1, ensure_ascii=False))
    print(json.dumps({**stats, "books": {k: v["import_stack"] for k, v in books.items()}}, ensure_ascii=False, indent=1))


if __name__ == "__main__":
    main()
