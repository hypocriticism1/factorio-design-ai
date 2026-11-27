"""Adapter for storkme/spaghettio (Rust auto-designer; no license file -> not vendored).

Spaghettio's pipeline (solver -> bus layout -> blueprint export -> 23 validation checks) lives
in crates/core. It has no stable CLI for generation; its web app calls the WASM bindings.
This adapter expects a small user-built wrapper binary (see docs/spaghettio.md) given by
SPAGHETTIO_BIN that accepts `--item <name> --rate <per-second> [--from-ore]` and prints one
blueprint string on stdout.

Phase 1 status: not runnable in the build environment (crates.io unreachable, so the Rust
workspace cannot be compiled offline). `available()` reports this honestly.
"""
from __future__ import annotations

import os
import shutil
import subprocess

from .base import DesignEngine, DesignRequest, DesignResult


class SpaghettioEngine(DesignEngine):
    name = "spaghettio"

    def __init__(self, binary: str | None = None, timeout: int = 600):
        self.binary = binary or os.environ.get("SPAGHETTIO_BIN") or shutil.which("spaghettio-generate")
        self.timeout = timeout

    def available(self) -> tuple[bool, str]:
        if not self.binary:
            return False, "SPAGHETTIO_BIN not set and spaghettio-generate not on PATH (see docs/spaghettio.md)"
        if not os.access(self.binary, os.X_OK):
            return False, f"{self.binary} is not executable"
        return True, "ok"

    def generate(self, req: DesignRequest) -> DesignResult:
        ok, why = self.available()
        if not ok:
            raise RuntimeError(why)
        rate_s = (req.rate_per_min or 60.0) / 60.0
        cmd = [self.binary, "--item", req.item, "--rate", f"{rate_s:g}"]
        if "ore" in " ".join(req.inputs):
            cmd.append("--from-ore")
        out = subprocess.run(cmd, capture_output=True, text=True, timeout=self.timeout, check=True)
        strings = [l.strip() for l in out.stdout.splitlines() if l.strip().startswith("0e")]
        return DesignResult(self.name, None, req, strings, notes=[out.stderr[-500:]] if out.stderr else [])
