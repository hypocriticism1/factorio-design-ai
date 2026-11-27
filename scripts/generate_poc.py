#!/usr/bin/env python3
"""Generate the proof-of-concept designs into data/generated/ (collected as source `generated-poc`).

Tries Spaghettio first (if a wrapper binary is configured), then falls back to the built-in
SimpleCircuitGenerator. Generated designs are kept apart from collected ones.
"""
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))

from factorio_design.adapters.base import DesignRequest  # noqa: E402
from factorio_design.adapters.simple_generator import SimpleCircuitGenerator  # noqa: E402
from factorio_design.adapters.spaghettio import SpaghettioEngine  # noqa: E402

out = ROOT / "data" / "generated"
out.mkdir(parents=True, exist_ok=True)
log = []
sp = SpaghettioEngine()
ok, why = sp.available()
log.append({"engine": "spaghettio", "available": ok, "reason": why})
if ok:
    res = sp.generate(DesignRequest(item="electronic-circuit", rate_per_min=180, inputs=["iron-plate", "copper-plate"]))
    for i, s in enumerate(res.blueprint_strings):
        (out / f"spaghettio-electronic-circuit-{i}.txt").write_text(s)
gen = SimpleCircuitGenerator()
for rate in (180, 720):
    res = gen.generate(DesignRequest(item="electronic-circuit", rate_per_min=rate,
                                     inputs=["iron-plate", "copper-plate"], machine="assembling-machine-2"))
    name = f"fda-simple-electronic-circuit-{int(rate)}pm.txt"
    (out / name).write_text(res.blueprint_strings[0])
    log.append({"engine": res.engine, "version": res.engine_version, "file": name, "notes": res.notes})
(out / "generation_log.json").write_text(json.dumps(log, indent=1))
print(json.dumps(log, indent=1))
