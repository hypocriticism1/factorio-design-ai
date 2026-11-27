"""In-game import verification through a Factorio headless server (optional).

The harness copies a tiny scenario mod into a temporary Factorio write-data directory.
The harness writes the blueprint strings into a generated `blueprints.lua` module inside
the mod (mods cannot read arbitrary files). On load the mod calls
`LuaItemStack.import_stack` on each and builds it as ghosts on a blank surface, then
writes per-blueprint results to `script-output/fda-results.txt`.

This needs a real Factorio 2.0 installation (FACTORIO_BIN pointing at the headless
binary). When it is absent the stage is recorded as NOT_RUN - never as verified.
"""
from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
from pathlib import Path

HARNESS_DIR = Path(__file__).parent / "lua_harness"


def factorio_available() -> str | None:
    b = os.environ.get("FACTORIO_BIN")
    if b and Path(b).is_file() and os.access(b, os.X_OK):
        return b
    return shutil.which("factorio")


def verify_import(strings: dict[str, str], timeout: int = 600) -> dict[str, dict]:
    """Return {id: {"result": "PASS"/"FAIL"/"NOT_RUN", "detail": ...}}."""
    binary = factorio_available()
    if not binary:
        return {k: {"result": "NOT_RUN", "detail": "Factorio headless binary not found (set FACTORIO_BIN)"} for k in strings}
    with tempfile.TemporaryDirectory() as td:
        td = Path(td)
        (td / "script-output").mkdir()
        (td / "mods").mkdir()
        mod = td / "mods" / "fda-import-check_0.1.0"
        shutil.copytree(HARNESS_DIR / "fda-import-check", mod)
        ids = list(strings)
        (mod / "blueprints.lua").write_text(
            "return {\n" + "".join(f'{{id="{i}", bp=[[{strings[i]}]]}},\n' for i in ids) + "}\n")
        cfg = td / "config.ini"
        cfg.write_text(f"[path]\nread-data=__PATH__executable__/../../data\nwrite-data={td}\n")
        save = td / "fda.zip"
        subprocess.run([binary, "--config", str(cfg), "--create", str(save)], check=True, timeout=timeout,
                       capture_output=True)
        proc = subprocess.run([binary, "--config", str(cfg), "--benchmark", str(save), "--benchmark-ticks", "2",
                               "--mod-directory", str(td / "mods")], timeout=timeout, capture_output=True, text=True)
        res_file = td / "script-output" / "fda-results.txt"
        out = {}
        if res_file.exists():
            for line in res_file.read_text().splitlines():
                parts = line.split("\t", 2)
                if len(parts) >= 2:
                    out[parts[0]] = {"result": "PASS" if parts[1] == "0" else "FAIL",
                                     "detail": parts[2] if len(parts) > 2 else f"import_stack={parts[1]}"}
        for i in ids:
            out.setdefault(i, {"result": "FAIL", "detail": "no result from harness; stderr: " + proc.stderr[-300:]})
        return out
