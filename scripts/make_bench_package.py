#!/usr/bin/env python3
"""Build the blueprint bench package (Windows runner) and ingest its results.

  python3 scripts/make_bench_package.py package [--limit 150] [--out build/fda-bench]
  python3 scripts/make_bench_package.py ingest <fda-bench.txt>

Candidates: base-game blueprints (1.1 or 2.x, no DLC, no mods) that the game can import, with
belt-only interfaces whose items are all known, no fluids, no trains/rails, <= 3000 entities and
a theoretical output. Ports with two items get a lane-swapped variant ("<id>~swap").
"""
import argparse
import json
import math
import shutil
import sqlite3
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))
DB = ROOT / ".local/catalog.sqlite"
WARMUP, MEASURE = 7200, 10800

PS1 = r'''$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$exe = Join-Path (Split-Path -Parent $here) "bin\x64\factorio.exe"
$wd = Join-Path $here "wd"; $mods = Join-Path $wd "mods"; $mod = Join-Path $mods "fda-bench_0.1.0"
$res = Join-Path $here "results"; $so = Join-Path $wd "script-output"
New-Item -ItemType Directory -Force -Path $wd, $mods, $res, (Join-Path $wd "saves") | Out-Null
$cfg = Join-Path $wd "config.ini"
Set-Content -Encoding ASCII -Path $cfg -Value ("[path]`r`nread-data=__PATH__executable__/../../data`r`nwrite-data=" + ($wd -replace '\\','/') + "`r`n")
Set-Content -Encoding ASCII -Path (Join-Path $mods "mod-list.json") -Value '{"mods":[{"name":"base","enabled":true},{"name":"fda-bench","enabled":true}]}'
$parts = Get-ChildItem (Join-Path $here "parts") -Filter "bench_*.lua" | Sort-Object Name
$i = 0
foreach ($b in $parts) {
  $i++
  $out = Join-Path $res ($b.BaseName + ".txt")
  if (Test-Path $out) { Write-Host "[$i/$($parts.Count)] $($b.Name) already done"; continue }
  if (Test-Path $mod) { Remove-Item -Recurse -Force $mod }
  Copy-Item -Recurse (Join-Path $here "mod") $mod
  Copy-Item $b.FullName (Join-Path $mod "bench.lua")
  $save = Join-Path $wd "saves\bench.zip"; if (Test-Path $save) { Remove-Item -Force $save }
  $st = Join-Path $so "fda-bench.txt"; if (Test-Path $st) { Remove-Item -Force $st }
  Write-Host "[$i/$($parts.Count)] $($b.Name): building benches..."
  Start-Process -FilePath $exe -ArgumentList @("--config", "`"$cfg`"", "--mod-directory", "`"$mods`"", "--create", "`"$save`"") -Wait -NoNewWindow
  Write-Host "    simulating __TICKS__ ticks..."
  Start-Process -FilePath $exe -ArgumentList @("--config", "`"$cfg`"", "--mod-directory", "`"$mods`"", "--benchmark", "`"$save`"", "--benchmark-ticks", "__TICKS__", "--disable-audio") -Wait -NoNewWindow
  if (Test-Path $st) { Copy-Item -Force $st $out }
  Copy-Item -Force (Join-Path $wd "factorio-current.log") (Join-Path $res ($b.BaseName + ".log"))
}
Write-Host "Finished. Results in $res"
'''


def candidates(limit):
    from factorio_design.parsers.codec import decode
    con = sqlite3.connect(DB)
    con.row_factory = sqlite3.Row
    rows = con.execute("""SELECT id, label, string, interfaces, theoretical_output, entity_count, entities, edition,
        game_version, primary_category, redistributable, status FROM blueprints
        WHERE duplicate_of IS NULL AND status IN ('STATIC_VALID','GAME_IMPORT_VERIFIED','SIMULATION_VERIFIED')
        AND edition IN ('legacy','vanilla') AND has_trains=0 AND entity_count <= 3000""").fetchall()
    out = []
    for r in rows:
        it = json.loads(r["interfaces"] or "{}")
        ins, outs = it.get("inputs", []), it.get("outputs", [])
        theo = json.loads(r["theoretical_output"] or "null") or {}
        ents = json.loads(r["entities"])
        if not ins or not outs or it.get("fluids_in") or it.get("fluids_out") or it.get("chest_inputs"):
            continue
        if any(not p["items"] for p in ins) or any(i.isupper() for p in ins for i in p["items"]):
            continue
        if any("rail" in n for n in ents):
            continue
        from factorio_design.gamedata import load as _gd
        items_db = _gd().items
        if any((items_db.get(i) or {}).get("origin", "base") != "base" for p in ins for i in p["items"]):
            continue   # needs Space Age items (reference recipes are the Space-Age-enabled ones)
        out_items = {i for p in outs for i in p["items"]}
        expect = {k: v for k, v in theo.items() if k in out_items}
        if not expect:
            continue
        out.append((r, ins, outs, expect))
    # spread over categories, prefer game-verified, then smaller
    out.sort(key=lambda x: (x[0]["status"] != "GAME_IMPORT_VERIFIED", x[0]["entity_count"]))
    seen_cat, picked = {}, []
    for x in out:
        c = x[0]["primary_category"]
        if seen_cat.get(c, 0) >= max(8, limit // 6):
            continue
        seen_cat[c] = seen_cat.get(c, 0) + 1
        picked.append(x)
        if len(picked) >= limit:
            break
    benches = []
    for r, ins, outs, expect in picked:
        body = decode(r["string"])["blueprint"]
        xs = [float(e["position"]["x"]) for e in body.get("entities", [])]
        ys = [float(e["position"]["y"]) for e in body.get("entities", [])]
        base = {"id": r["id"], "bp": r["string"], "ref": [min(xs), min(ys)],
                "inputs": [{"t": p["tile"], "items": p["items"], "lanes": p.get("lanes", [1, 2])} for p in ins],
                "outputs": [{"t": p["tile"]} for p in outs], "drains": it_drains(r), "expect": expect}
        benches.append(base)
    return benches


def it_drains(r):
    return json.loads(r["interfaces"] or "{}").get("drains", [])


def lua_bench(b):
    q = lambda s: '"' + s.replace('"', '\\"') + '"'
    ins = ", ".join("{%d, %d, items={%s}, lanes={%s}}" % (p["t"][0], p["t"][1], ", ".join(q(i) for i in p["items"]),
                                                         ", ".join(str(l) for l in p["lanes"])) for p in b["inputs"])
    drains = ", ".join("{%d, %d}" % (t[0], t[1]) for t in b.get("drains", []))
    outs = ", ".join("{%d, %d}" % (p["t"][0], p["t"][1]) for p in b["outputs"])
    exp = ", ".join("[%s]=%s" % (q(k), round(v, 4)) for k, v in b["expect"].items())
    return ('{id=%s, bp=[[%s]], ref={%s, %s}, inputs={%s}, outputs={%s}, drains={%s}, expect={%s}},\n'
            % (q(b["id"]), b["bp"], b["ref"][0], b["ref"][1], ins, outs, drains, exp))


def package(a):
    out = Path(a.out)
    if out.exists():
        shutil.rmtree(out)
    shutil.copytree(ROOT / "src/factorio_design/sim/fda-bench", out / "mod")
    (out / "parts").mkdir()
    benches = candidates(a.limit)
    per = a.per_part
    for n, i in enumerate(range(0, len(benches), per), 1):
        part = benches[i:i + per]
        (out / "parts" / f"bench_{n:03d}.lua").write_text(
            f"return {{warmup={WARMUP}, measure={MEASURE}, benches={{\n" + "".join(lua_bench(b) for b in part) + "}}\n")
    (out / "manifest.json").write_text(json.dumps([{k: v for k, v in b.items() if k != "bp"} for b in benches], indent=1))
    (out / "run_bench.ps1").write_text(PS1.replace("__TICKS__", str(WARMUP + MEASURE + 60)))
    (out / "run_bench.bat").write_bytes(b'@echo off\r\npowershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0run_bench.ps1"\r\npause\r\n')
    print(f"{len(benches)} benches in {math.ceil(len(benches) / per)} parts -> {out}")


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    pk = sub.add_parser("package")
    pk.add_argument("--limit", type=int, default=150)
    pk.add_argument("--per-part", type=int, default=40)
    pk.add_argument("--out", default=str(ROOT / "build/fda-bench"))
    a = ap.parse_args()
    {"package": package}[a.cmd](a)
