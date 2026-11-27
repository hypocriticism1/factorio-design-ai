#!/usr/bin/env python3
"""Build a self-contained game-verification package for a Windows/Linux Factorio install.

Output: build/fda-verify/
  mod/                 the fda-import-check mod (control.lua + info.json for the target version)
  chunks/blueprints_NNN.lua   blueprint strings, CHUNK entries per run
  manifest.json        chunk -> ids
  run_verify.ps1 / run_verify.bat   Windows runner (isolated write-data, no user mods touched)
  run_verify.sh        Linux runner

After running, feed results back with:  python3 scripts/ingest_game_results.py <results dir>
"""
import argparse
import json
import shutil
import sqlite3
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
HARNESS = ROOT / "src/factorio_design/validators/lua_harness/fda-import-check"

PS1 = r'''# factorio-design-ai: in-game import check. Uses an isolated write-data folder next to this
# script, so your saves, settings and mods are not touched.
$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$exe = Join-Path (Split-Path -Parent $here) "bin\x64\factorio.exe"
if (-not (Test-Path $exe)) { Write-Host "factorio.exe not found at $exe"; exit 1 }
$wd = Join-Path $here "wd"
$mods = Join-Path $wd "mods"
$mod = Join-Path $mods "fda-import-check_0.1.0"
$res = Join-Path $here "results"
New-Item -ItemType Directory -Force -Path $wd, $mods, $res, (Join-Path $wd "saves") | Out-Null
$cfg = Join-Path $wd "config.ini"
$wdSlash = $wd -replace '\\','/'
Set-Content -Encoding ASCII -Path $cfg -Value "[path]`r`nread-data=__PATH__executable__/../../data`r`nwrite-data=$wdSlash`r`n"
Set-Content -Encoding ASCII -Path (Join-Path $mods "mod-list.json") -Value '{"mods":[{"name":"base","enabled":true},{"name":"fda-import-check","enabled":true}]}'
$chunks = Get-ChildItem (Join-Path $here "chunks") -Filter "blueprints_*.lua" | Sort-Object Name
$i = 0
foreach ($c in $chunks) {
  $i++
  $out = Join-Path $res ($c.BaseName + ".txt")
  if (Test-Path $out) { Write-Host "[$i/$($chunks.Count)] $($c.Name) already done"; continue }
  if (Test-Path $mod) { Remove-Item -Recurse -Force $mod }
  Copy-Item -Recurse (Join-Path $here "mod") $mod
  Copy-Item $c.FullName (Join-Path $mod "blueprints.lua")
  $so = Join-Path $wd "script-output\fda-results.txt"
  if (Test-Path $so) { Remove-Item -Force $so }
  $save = Join-Path $wd ("saves\check_" + $c.BaseName + ".zip")
  if (Test-Path $save) { Remove-Item -Force $save }
  Write-Host "[$i/$($chunks.Count)] $($c.Name) ..."
  $t = Get-Date
  $p = Start-Process -FilePath $exe -ArgumentList @("--config", "`"$cfg`"", "--mod-directory", "`"$mods`"", "--create", "`"$save`"") -Wait -PassThru -NoNewWindow
  if (Test-Path $so) {
    Move-Item -Force $so $out
    Write-Host ("    done in {0:N0}s, exit {1}" -f ((Get-Date) - $t).TotalSeconds, $p.ExitCode)
  } else {
    Write-Host "    NO RESULT (exit $($p.ExitCode)). See $wd\factorio-current.log"
    Copy-Item -Force (Join-Path $wd "factorio-current.log") (Join-Path $res ($c.BaseName + ".log")) -ErrorAction SilentlyContinue
  }
}
Copy-Item -Force (Join-Path $wd "factorio-current.log") (Join-Path $res "last-run.log") -ErrorAction SilentlyContinue
Write-Host "Finished. Results in $res"
'''

BAT = '@echo off\r\npowershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0run_verify.ps1"\r\npause\r\n'

SH = r'''#!/usr/bin/env bash
# Linux runner: FACTORIO_BIN=/path/to/bin/x64/factorio ./run_verify.sh
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; bin="${FACTORIO_BIN:?set FACTORIO_BIN}"
wd="$here/wd"; mods="$wd/mods"; mod="$mods/fda-import-check_0.1.0"; res="$here/results"
mkdir -p "$wd/saves" "$mods" "$res"
printf '[path]\nread-data=__PATH__executable__/../../data\nwrite-data=%s\n' "$wd" > "$wd/config.ini"
echo '{"mods":[{"name":"base","enabled":true},{"name":"fda-import-check","enabled":true}]}' > "$mods/mod-list.json"
for c in "$here"/chunks/blueprints_*.lua; do
  b="$(basename "$c" .lua)"; [ -f "$res/$b.txt" ] && continue
  rm -rf "$mod"; cp -r "$here/mod" "$mod"; cp "$c" "$mod/blueprints.lua"
  rm -f "$wd/script-output/fda-results.txt" "$wd/saves/check_$b.zip"
  "$bin" --config "$wd/config.ini" --mod-directory "$mods" --create "$wd/saves/check_$b.zip" >/dev/null || true
  mv "$wd/script-output/fda-results.txt" "$res/$b.txt" || cp "$wd/factorio-current.log" "$res/$b.log"
done
'''


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--db", default=str(ROOT / "data/catalog/catalog.sqlite"))
    ap.add_argument("--out", default=str(ROOT / "build/fda-verify"))
    ap.add_argument("--factorio-version", default="2.1", help="major.minor of the target game (info.json)")
    ap.add_argument("--chunk", type=int, default=100)
    ap.add_argument("--max-chunk-bytes", type=int, default=10_000_000)
    ap.add_argument("--editions", default="legacy,vanilla", help="editions the target install can load")
    ap.add_argument("--no-books", dest="books", action="store_false", help="skip exports/books/*.txt")
    ap.add_argument("--untested-only", action="store_true",
                    help="only blueprints still at STATIC_VALID (not yet run in the game)")
    a = ap.parse_args()
    a.status = ["STATIC_VALID"] if a.untested_only else ["STATIC_VALID", "GAME_IMPORT_VERIFIED"]
    out = Path(a.out)
    if out.exists():
        shutil.rmtree(out)
    (out / "chunks").mkdir(parents=True)
    shutil.copytree(HARNESS, out / "mod")
    info = json.loads((out / "mod/info.json").read_text())
    info["factorio_version"] = a.factorio_version
    (out / "mod/info.json").write_text(json.dumps(info, indent=1))
    con = sqlite3.connect(a.db)
    eds = a.editions.split(",")
    rows = con.execute(
        f"SELECT id, string, entity_count FROM blueprints WHERE duplicate_of IS NULL AND status IN "
        f"({','.join('?' * len(a.status))}) AND edition IN ({','.join('?' * len(eds))}) ORDER BY entity_count",
        [*a.status, *eds]).fetchall()
    entries = [(r[0], r[1]) for r in rows]
    if a.books:
        for f in sorted((ROOT / "exports/books").rglob("*.txt")):
            entries.append(("book:" + f.relative_to(ROOT / "exports/books").as_posix(), f.read_text().strip()))
    manifest = {}
    parts, cur, size = [], [], 0
    for e in entries:
        if cur and (len(cur) >= a.chunk or size + len(e[1]) > a.max_chunk_bytes):
            parts.append(cur)
            cur, size = [], 0
        cur.append(e)
        size += len(e[1])
    if cur:
        parts.append(cur)
    for n, part in enumerate(parts, 1):
        name = f"blueprints_{n:03d}"
        body = "return {\n" + "".join(f'{{id="{e}", bp=[[{s}]]}},\n' for e, s in part) + "}\n"
        assert "]]" not in "".join(s for _, s in part)
        (out / "chunks" / f"{name}.lua").write_text(body, encoding="ascii")
        manifest[name] = [e for e, _ in part]
    (out / "manifest.json").write_text(json.dumps(manifest, indent=1))
    (out / "run_verify.ps1").write_text(PS1, encoding="utf-8")
    (out / "run_verify.bat").write_bytes(BAT.encode("ascii"))
    (out / "run_verify.sh").write_text(SH)
    print(f"{len(entries)} entries in {len(manifest)} chunks -> {out}")


if __name__ == "__main__":
    main()
