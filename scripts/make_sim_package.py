#!/usr/bin/env python3
"""Multi-seed simulation package (Windows runner) and planner driver.

  python3 scripts/make_sim_package.py package --seeds 689207087 --random 4 --out build/fda-sim2
      -> mod/, seeds.txt, map-gen/<seed>.json, run_scan_all.bat, run_build_all.bat
  python3 scripts/make_sim_package.py plan --results <dir with <seed>/fda-scan.txt> --out <dir>/plans
      -> plans/<seed>.lua (+ reports/sim/seed-<seed>/plan.png, notes)

Step 1 (Windows): run_scan_all.bat creates one map per seed and writes results/<seed>/fda-scan.txt
Step 2 (here):    plan
Step 3 (Windows): run_build_all.bat builds each plan on its map, simulates 36,000 ticks,
                  writes results/<seed>/fda-stats.txt
"""
import argparse
import json
import secrets
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))

COMMON = r'''$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$exe = Join-Path (Split-Path -Parent $here) "bin\x64\factorio.exe"
$wd = Join-Path $here "wd"; $mods = Join-Path $wd "mods"; $mod = Join-Path $mods "fda-sim_0.1.0"
$res = Join-Path $here "results"; $so = Join-Path $wd "script-output"
New-Item -ItemType Directory -Force -Path $wd, $mods, $res, (Join-Path $wd "saves") | Out-Null
$cfg = Join-Path $wd "config.ini"
Set-Content -Encoding ASCII -Path $cfg -Value ("[path]`r`nread-data=__PATH__executable__/../../data`r`nwrite-data=" + ($wd -replace '\\','/') + "`r`n")
Set-Content -Encoding ASCII -Path (Join-Path $mods "mod-list.json") -Value '{"mods":[{"name":"base","enabled":true},{"name":"fda-sim","enabled":true}]}'
if (Test-Path $mod) { Remove-Item -Recurse -Force $mod }
Copy-Item -Recurse (Join-Path $here "mod") $mod
$seeds = Get-Content (Join-Path $here "seeds.txt") | Where-Object { $_.Trim() -ne "" }
'''

SCAN = COMMON + r'''
foreach ($s in $seeds) {
  $out = Join-Path $res $s; New-Item -ItemType Directory -Force -Path $out | Out-Null
  if (Test-Path (Join-Path $out "fda-scan.txt")) { Write-Host "seed $s already scanned"; continue }
  $save = Join-Path $wd "saves\map_$s.zip"; if (Test-Path $save) { Remove-Item -Force $save }
  Write-Host "seed ${s}: creating map and scanning..."
  $p = Start-Process -FilePath $exe -ArgumentList @("--config", "`"$cfg`"", "--mod-directory", "`"$mods`"", "--map-gen-settings", "`"$(Join-Path $here "map-gen\$s.json")`"", "--create", "`"$save`"") -Wait -PassThru -NoNewWindow
  Copy-Item -Force (Join-Path $so "fda-scan.txt") (Join-Path $out "fda-scan.txt")
  Copy-Item -Force (Join-Path $wd "factorio-current.log") (Join-Path $out "scan.log")
}
Write-Host "All scans done. Results in $res"
'''

BUILD = COMMON + r'''
foreach ($s in $seeds) {
  $out = Join-Path $res $s; New-Item -ItemType Directory -Force -Path $out | Out-Null
  $plan = Join-Path $here "plans\$s.lua"
  if (-not (Test-Path $plan)) { Write-Host "seed ${s}: no plan (planner failed or not run) - skipped"; continue }
  $save = Join-Path $wd "saves\map_$s.zip"
  if (-not (Test-Path $save)) { Write-Host "seed ${s}: map save missing - run run_scan_all.bat"; continue }
  Copy-Item -Force $plan (Join-Path $mod "fda_plan.lua")
  $st = Join-Path $so "fda-stats.txt"; if (Test-Path $st) { Remove-Item -Force $st }
  Write-Host "seed ${s}: building and simulating 36000 ticks..."
  $p = Start-Process -FilePath $exe -ArgumentList @("--config", "`"$cfg`"", "--mod-directory", "`"$mods`"", "--benchmark", "`"$save`"", "--benchmark-ticks", "36100", "--disable-audio") -Wait -PassThru -NoNewWindow
  Copy-Item -Force $st (Join-Path $out "fda-stats.txt") -ErrorAction SilentlyContinue
  Copy-Item -Force (Join-Path $wd "factorio-current.log") (Join-Path $out "build.log")
}
Remove-Item -Force (Join-Path $mod "fda_plan.lua") -ErrorAction SilentlyContinue
Write-Host "All builds done. Results in $res"
'''


def bat(name):
    return f'@echo off\r\npowershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0{name}.ps1"\r\npause\r\n'.encode()


def package(a):
    out = Path(a.out)
    if out.exists():
        shutil.rmtree(out)
    shutil.copytree(ROOT / "src/factorio_design/sim/fda-sim", out / "mod")
    seeds = [int(s) for s in a.seeds] + [secrets.randbelow(2**32 - 1) for _ in range(a.random)]
    (out / "seeds.txt").write_text("\n".join(map(str, seeds)) + "\n")
    (out / "map-gen").mkdir()
    for s in seeds:
        (out / "map-gen" / f"{s}.json").write_text(json.dumps({"peaceful_mode": True, "seed": s}))
    for n, body in (("run_scan_all", SCAN), ("run_build_all", BUILD)):
        (out / f"{n}.ps1").write_text(body)
        (out / f"{n}.bat").write_bytes(bat(n))
    (out / "plans").mkdir()
    print("seeds:", seeds)


def plan(a):
    from factorio_design.sim.planner import Scan, plan_circuit_factory
    from factorio_design.sim.render import render
    res = Path(a.results)
    outp = Path(a.out)
    outp.mkdir(parents=True, exist_ok=True)
    summary = {}
    for scan_file in sorted(res.glob("*/fda-scan.txt")):
        seed = scan_file.parent.name
        rep = ROOT / "reports" / "sim" / f"seed-{seed}"
        rep.mkdir(parents=True, exist_ok=True)
        shutil.copy(scan_file, rep / "fda-scan.txt")
        try:
            p, wires = plan_circuit_factory(Scan.parse(scan_file.read_text()))
        except Exception as e:  # report and continue with the other seeds
            summary[seed] = {"ok": False, "error": str(e)}
            (rep / "plan_notes.txt").write_text(f"PLANNING FAILED: {e}\n")
            continue
        (outp / f"{seed}.lua").write_text(p.to_lua(wires))
        (rep / "fda_plan.lua").write_text(p.to_lua(wires))
        (rep / "plan_notes.txt").write_text("\n".join(p.notes) + "\n")
        render(p, rep / "plan.png")
        summary[seed] = {"ok": True, "entities": len(p.ents), "notes": p.notes}
    print(json.dumps(summary, indent=1, ensure_ascii=False))


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    pk = sub.add_parser("package")
    pk.add_argument("--seeds", nargs="*", default=[])
    pk.add_argument("--random", type=int, default=4)
    pk.add_argument("--out", default=str(ROOT / "build/fda-sim2"))
    pl = sub.add_parser("plan")
    pl.add_argument("--results", required=True)
    pl.add_argument("--out", required=True)
    a = ap.parse_args()
    {"package": package, "plan": plan}[a.cmd](a)
