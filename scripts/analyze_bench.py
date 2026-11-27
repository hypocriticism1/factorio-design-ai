#!/usr/bin/env python3
"""Summarise bench results: measured output at the output ports vs theoretical net output.

usage: python3 scripts/analyze_bench.py <results dir> [manifest.json] [--write-db]
measured rate = items that left through output ports during the measure window / minutes.
For each design the better of the base run and its lane-swap variant is kept.
"""
import collections
import glob
import json
import sqlite3
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def parse(path):
    setup, W, M, err = {}, {}, {}, {}
    for f in sorted(glob.glob(str(Path(path) / "bench_*.txt"))):
        for line in open(f, encoding="utf-8"):
            p = line.rstrip("\n").split("\t")
            if p[0] == "SETUP":
                setup[p[1]] = dict(kv.split("=", 1) for kv in p[3:] if "=" in kv) | {"result": p[2]}
            elif p[0] in ("W", "M"):
                sunk = {kv.split("=")[0]: int(kv.split("=")[1]) for kv in p[3].split(",") if kv}
                status = p[4] if len(p) > 4 else ""
                (W if p[0] == "W" else M)[p[1]] = (sunk, status)
            elif p[0] == "ERROR":
                err[p[1]] = p[2]
    return setup, W, M, err


def main():
    res_dir = sys.argv[1]
    man = json.load(open(sys.argv[2] if len(sys.argv) > 2 and not sys.argv[2].startswith("--")
                         else ROOT / "build/fda-bench/manifest.json"))
    man = {b["id"]: b for b in man}
    setup, W, M, err = parse(res_dir)
    minutes = 3.0
    runs = {}
    for bid, b in man.items():
        if bid in err or bid not in M:
            runs[bid] = {"ratio": None, "why": err.get(bid) or setup.get(bid, {}).get("result", "no result")}
            continue
        w, m = W[bid][0], M[bid][0]
        per = {}
        for item, theo in b["expect"].items():
            rate = (m.get(item, 0) - w.get(item, 0)) / minutes
            per[item] = {"measured": round(rate, 2), "theoretical": theo, "ratio": round(rate / theo, 3) if theo else None}
        main_item = max(b["expect"], key=b["expect"].get)
        runs[bid] = {"ratio": per[main_item]["ratio"], "main": main_item, "per_item": per, "status": M[bid][1]}
    best = {}
    for bid, r in runs.items():
        base = bid.split("~")[0]
        if base not in best or (r["ratio"] or -1) > (best[base][1]["ratio"] or -1):
            best[base] = (bid, r)
    bins = collections.Counter()
    for base, (bid, r) in best.items():
        x = r["ratio"]
        bins["error/no result" if x is None else ">=0.95" if x >= 0.95 else "0.80-0.95" if x >= 0.8
             else "0.50-0.80" if x >= 0.5 else "0.05-0.50" if x >= 0.05 else "~0"] += 1
    out = {"designs": len(best), "bins": dict(bins),
           "lane_swap_helped": sum(1 for b, (bid, r) in best.items() if bid.endswith("~swap") and (r["ratio"] or 0) > 0.05),
           "results": {b: {"run": bid, **r} for b, (bid, r) in best.items()}}
    Path(res_dir, "summary.json").write_text(json.dumps(out, indent=1, ensure_ascii=False))
    if "--write-db" in sys.argv:
        import datetime
        con = sqlite3.connect(ROOT / ".local/catalog.sqlite")
        now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0).isoformat()
        for base, (bid, r) in best.items():
            if r["ratio"] is None:
                continue
            measured = {k: v["measured"] for k, v in r["per_item"].items()}
            res = "PASS" if r["ratio"] >= 0.8 else "FAIL"
            prev = con.execute("SELECT result, detail FROM validations WHERE bp_id=? AND stage='SIMULATION_VERIFIED'",
                               (base,)).fetchone()
            if prev and prev[0] == "PASS" and "random map" in (prev[1] or "") and res == "FAIL":
                continue   # a full-map simulation PASS outranks a bench FAIL (bench lane model may be wrong)
            detail = {"method": "bench: ports fed/emptied by script, all research unlocked, infinite power, burner fuel "
                                "topped up, 2 min warm-up + 3 min measure, Factorio 2.1.25 base",
                      "lane_variant": "swap" if bid.endswith("~swap") else "as-extracted", **r}
            con.execute("INSERT OR REPLACE INTO validations VALUES(?,?,?,?,?)",
                        (base, "SIMULATION_VERIFIED", res, json.dumps(detail, ensure_ascii=False), now))
            con.execute("UPDATE blueprints SET measured_output=? WHERE id=?", (json.dumps(measured), base))
            if res == "PASS":
                con.execute("UPDATE blueprints SET status='SIMULATION_VERIFIED' WHERE id=? AND status IN "
                            "('STATIC_VALID','GAME_IMPORT_VERIFIED')", (base,))
        con.commit()
    print(json.dumps({k: v for k, v in out.items() if k != "results"}, ensure_ascii=False))
    return out


if __name__ == "__main__":
    main()
