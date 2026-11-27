#!/usr/bin/env python3
"""Windows test package for the factorio-design-ai mod (mod/factorio-design-ai + mod/fda-modtest).

  python3 scripts/make_modtest_package.py --seeds 689207087 3795623266 --random 2 --out build/fda-modtest

On Windows: put the folder next to bin/ in the Factorio install and run run_modtest.bat. For each seed
it creates a peaceful map, then runs it twice with --benchmark (mode ghost, mode instant). The test
mod plans through the mod's remote interface, applies, and records production for 36,000 ticks to
results/<seed>-<mode>/fda-modtest.txt.
"""
import argparse
import json
import secrets
import shutil
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

PS = r'''$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$exe = Join-Path (Split-Path -Parent $here) "bin\x64\factorio.exe"
$wd = Join-Path $here "wd"; $mods = Join-Path $wd "mods"
$res = Join-Path $here "results"; $so = Join-Path $wd "script-output"
New-Item -ItemType Directory -Force -Path $wd, $mods, $res, (Join-Path $wd "saves") | Out-Null
$cfg = Join-Path $wd "config.ini"
Set-Content -Encoding ASCII -Path $cfg -Value ("[path]`r`nread-data=__PATH__executable__/../../data`r`nwrite-data=" + ($wd -replace '\\','/') + "`r`n")
Set-Content -Encoding ASCII -Path (Join-Path $mods "mod-list.json") -Value '{"mods":[{"name":"base","enabled":true},{"name":"factorio-design-ai","enabled":true},{"name":"fda-modtest","enabled":true}]}'
foreach ($m in @("factorio-design-ai", "fda-modtest")) {
  $dst = Join-Path $mods ($m + "_0.1.0"); if (Test-Path $dst) { Remove-Item -Recurse -Force $dst }
  Copy-Item -Recurse (Join-Path $here ("mods\" + $m)) $dst
}
$test = Join-Path $mods "fda-modtest_0.1.0"
$seeds = Get-Content (Join-Path $here "seeds.txt") | Where-Object { $_.Trim() -ne "" }
foreach ($s in $seeds) {
  $save = Join-Path $wd "saves\map_$s.zip"
  if (-not (Test-Path $save)) {
    Write-Host "seed ${s}: creating map..."
    Start-Process -FilePath $exe -ArgumentList @("--config", "`"$cfg`"", "--mod-directory", "`"$mods`"", "--map-gen-settings", "`"$(Join-Path $here "map-gen\$s.json")`"", "--create", "`"$save`"") -Wait -NoNewWindow
  }
  foreach ($mode in @("ghost", "instant")) {
    $out = Join-Path $res "$s-$mode"; New-Item -ItemType Directory -Force -Path $out | Out-Null
    if (Test-Path (Join-Path $out "fda-modtest.txt")) { Write-Host "seed $s $mode already done"; continue }
    Set-Content -Encoding ASCII -Path (Join-Path $test "fda_mode.lua") -Value "return `"$mode`""
    $st = Join-Path $so "fda-modtest.txt"; if (Test-Path $st) { Remove-Item -Force $st }
    Write-Host "seed ${s} ${mode}: plan + place + simulate 36000 ticks..."
    Start-Process -FilePath $exe -ArgumentList @("--config", "`"$cfg`"", "--mod-directory", "`"$mods`"", "--benchmark", "`"$save`"", "--benchmark-ticks", "36100", "--disable-audio") -Wait -NoNewWindow
    Copy-Item -Force $st (Join-Path $out "fda-modtest.txt") -ErrorAction SilentlyContinue
    Copy-Item -Force (Join-Path $wd "factorio-current.log") (Join-Path $out "run.log")
  }
}
Write-Host "All done. Results in $res"
'''


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seeds", nargs="*", default=[])
    ap.add_argument("--random", type=int, default=2)
    ap.add_argument("--out", default=str(ROOT / "build/fda-modtest"))
    a = ap.parse_args()
    out = Path(a.out)
    if out.exists():
        shutil.rmtree(out)
    for m in ("factorio-design-ai", "fda-modtest"):
        shutil.copytree(ROOT / "mod" / m, out / "mods" / m)
    seeds = [int(s) for s in a.seeds] + [secrets.randbelow(2**32 - 1) for _ in range(a.random)]
    (out / "seeds.txt").write_text("\n".join(map(str, seeds)) + "\n")
    (out / "map-gen").mkdir()
    for s in seeds:
        (out / "map-gen" / f"{s}.json").write_text(json.dumps({"peaceful_mode": True, "seed": s}))
    (out / "run_modtest.ps1").write_text(PS)
    (out / "run_modtest.bat").write_bytes(
        b'@echo off\r\npowershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0run_modtest.ps1"\r\npause\r\n')
    print("seeds:", seeds)


if __name__ == "__main__":
    main()
