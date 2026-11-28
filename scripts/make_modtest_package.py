#!/usr/bin/env python3
r"""Windows test package for the factorio-design-ai mod (mod/factorio-design-ai + mod/fda-modtest).

  python3 scripts/make_modtest_package.py --seeds 689207087 3795623266 --random 2 --out build/fda-modtest

On Windows: put the folder anywhere below the Factorio install (we use Factorio\fda-test\runs\<name>)
and run run_modtest.bat. Maps are shared through Factorio\fda-test\maps. For each seed
it creates a peaceful map; runs.txt lists (seed, product, mode) runs, each a --benchmark of that map. The test
mod plans through the mod's remote interface, applies, and records production for 36,000 ticks to
results/<seed>-<product>-<mode>/fda-modtest.txt.
"""
import argparse
import json
import secrets
import shutil
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

PS = r'''$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
# the package may sit anywhere below the Factorio folder (e.g. Factorio\fda-test\runs\<name>): walk up to bin\
$root = $here
while ($root -and -not (Test-Path (Join-Path $root "bin\x64\factorio.exe"))) { $root = Split-Path -Parent $root }
if (-not $root) { Write-Host "factorio.exe not found above $here"; exit 1 }
$exe = Join-Path $root "bin\x64\factorio.exe"
# maps shared between test runs (Factorio\fda-test\maps)
$maps = Join-Path $root "fda-test\maps"; New-Item -ItemType Directory -Force -Path $maps | Out-Null
$wd = Join-Path $here "wd"; $mods = Join-Path $wd "mods"
$res = Join-Path $here "results"; $so = Join-Path $wd "script-output"
New-Item -ItemType Directory -Force -Path $wd, $mods, $res, (Join-Path $wd "saves") | Out-Null
$cfg = Join-Path $wd "config.ini"
Set-Content -Encoding ASCII -Path $cfg -Value ("[path]`r`nread-data=__PATH__executable__/../../data`r`nwrite-data=" + ($wd -replace '\\','/') + "`r`n")
Set-Content -Encoding ASCII -Path (Join-Path $mods "mod-list.json") -Value '{"mods":[{"name":"base","enabled":true},{"name":"factorio-design-ai","enabled":true},{"name":"fda-modtest","enabled":true}]}'
foreach ($m in @("factorio-design-ai", "fda-modtest")) {
  Get-ChildItem $mods -Directory -Filter ($m + "*") | Remove-Item -Recurse -Force
  $dst = Join-Path $mods $m
  Copy-Item -Recurse (Join-Path $here ("mods\" + $m)) $dst
}
$test = Join-Path $mods "fda-modtest"
$runs = Get-Content (Join-Path $here "runs.txt") | Where-Object { $_.Trim() -ne "" }
$i = 0
foreach ($line in $runs) {
  $i++
  $s, $product, $mode, $research, $power, $ticks = $line.Trim() -split "\s+"
  if (-not $ticks) { $ticks = "36100" }
  if (-not $research) { $research = "all" }; if (-not $power) { $power = "solar" }
  $save = Join-Path $wd "saves\map_$s.zip"
  $shared = Join-Path $maps "map_$s.zip"
  if (-not (Test-Path $save) -and (Test-Path $shared)) { Copy-Item $shared $save }
  if (-not (Test-Path $save)) {
    Write-Host "seed ${s}: creating map..."
    Start-Process -FilePath $exe -ArgumentList @("--config", "`"$cfg`"", "--mod-directory", "`"$mods`"", "--map-gen-settings", "`"$(Join-Path $here "map-gen\$s.json")`"", "--create", "`"$save`"") -Wait -NoNewWindow
  }
  if ((Test-Path $save) -and -not (Test-Path $shared)) { Copy-Item $save $shared }
  $out = Join-Path $res "$s-$product-$mode-$research-$power"; New-Item -ItemType Directory -Force -Path $out | Out-Null
  if (Test-Path (Join-Path $out "fda-modtest.txt")) { Write-Host "[$i/$($runs.Count)] $line already done"; continue }
  Set-Content -Encoding ASCII -Path (Join-Path $test "fda_mode.lua") -Value "return {mode = `"$mode`", product = `"$product`", research = `"$research`", power = `"$power`"}"
  $st = Join-Path $so "fda-modtest.txt"; if (Test-Path $st) { Remove-Item -Force $st }
  Write-Host "[$i/$($runs.Count)] seed $s $product $mode $research : plan + place + $ticks ticks..."
  Start-Process -FilePath $exe -ArgumentList @("--config", "`"$cfg`"", "--mod-directory", "`"$mods`"", "--benchmark", "`"$save`"", "--benchmark-ticks", "$ticks", "--disable-audio") -Wait -NoNewWindow
  Copy-Item -Force $st (Join-Path $out "fda-modtest.txt") -ErrorAction SilentlyContinue
  Copy-Item -Force (Join-Path $wd "factorio-current.log") (Join-Path $out "run.log")
  $sc = Join-Path $so "fda-scan.txt"; if (Test-Path $sc) { Move-Item -Force $sc (Join-Path $out "fda-scan.txt") }
}
Write-Host "All done. Results in $res"
'''


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seeds", nargs="*", default=[])
    ap.add_argument("--random", type=int, default=2)
    ap.add_argument("--out", default=str(ROOT / "build/fda-modtest"))
    ap.add_argument("--products", nargs="*",
                    default=["electronic-circuit", "automation-science-pack", "logistic-science-pack"])
    ap.add_argument("--extra", nargs="*", default=[], help="products run once (first seed, instant)")
    ap.add_argument("--runs", nargs="*", default=[],
                    help='run specs "SEEDS|SEED0,product,mode,research,power" (SEEDS = every seed)')
    a = ap.parse_args()
    out = Path(a.out)
    if out.exists():
        shutil.rmtree(out)
    for m in ("factorio-design-ai", "fda-modtest"):
        shutil.copytree(ROOT / "mod" / m, out / "mods" / m)
    seeds = [int(s) for s in a.seeds] + [secrets.randbelow(2**32 - 1) for _ in range(a.random)]
    for r in a.runs:   # every seed named in a run needs its map-gen file
        tok = r.replace(",", " ").split()[0]
        if tok.isdigit() and int(tok) not in seeds:
            seeds.append(int(tok))
    (out / "seeds.txt").write_text("\n".join(map(str, seeds)) + "\n")
    products = a.products
    if a.runs:
        runs = [r.replace(",", " ").replace("SEED0", str(seeds[0])).replace("SEEDS", "{s}") for r in a.runs]
        runs = [r.format(s=s) if "{s}" in r else r for r in runs for s in (seeds if "{s}" in r else [None])]
    else:
        runs = [f"{s} {p} instant" for s in seeds for p in products]
        runs += [f"{seeds[0]} {p} ghost" for p in products]
        runs += [f"{seeds[0]} {p} instant" for p in a.extra if p not in products]
    (out / "runs.txt").write_text("\n".join(runs) + "\n")
    (out / "map-gen").mkdir()
    for s in seeds:
        (out / "map-gen" / f"{s}.json").write_text(json.dumps({"peaceful_mode": True, "seed": s}))
    (out / "run_modtest.ps1").write_text(PS)
    (out / "run_modtest.bat").write_bytes(
        b'@echo off\r\npowershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0run_modtest.ps1"\r\npause\r\n')
    print("seeds:", seeds)


if __name__ == "__main__":
    main()
