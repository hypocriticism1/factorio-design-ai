"""Paths and source configuration."""
from __future__ import annotations

import os
import tomllib
from dataclasses import dataclass, field
from pathlib import Path


def project_root() -> Path:
    env = os.environ.get("FDA_HOME")
    if env:
        return Path(env).resolve()
    p = Path.cwd().resolve()
    for c in [p, *p.parents]:
        if (c / "sources.toml").exists() and (c / "pyproject.toml").exists():
            return c
    return p


@dataclass
class Paths:
    root: Path

    @property
    def data(self): return self.root / "data"
    @property
    def raw_public(self): return self.data / "raw"
    @property
    def raw_local(self): return self.root / ".local" / "raw"
    @property
    def normalized(self): return self.data / "normalized"
    @property
    def catalog(self): return self.data / "catalog"
    @property
    def quarantine(self): return self.data / "quarantine"
    @property
    def generated(self): return self.data / "generated"
    @property
    def db(self): return self.root / ".local" / "catalog.sqlite"   # full (incl. local-only) database
    @property
    def public_db(self): return self.catalog / "catalog.sqlite"    # redistributable subset
    @property
    def cache(self): return self.root / ".cache"
    @property
    def git_cache(self): return self.cache / "git"
    @property
    def http_cache(self): return self.cache / "http"
    @property
    def state(self): return self.cache / "state"
    @property
    def logs(self): return self.root / ".local" / "logs"
    @property
    def exports(self): return self.root / "exports"
    @property
    def blueprints(self): return self.root / "blueprints"
    @property
    def reports(self): return self.root / "reports"

    def ensure(self):
        for p in (self.raw_public, self.raw_local, self.normalized, self.catalog, self.quarantine, self.generated,
                  self.git_cache, self.http_cache, self.state, self.logs, self.exports / "books",
                  self.exports / "individual", self.reports):
            p.mkdir(parents=True, exist_ok=True)
        return self


@dataclass
class Override:
    glob: str
    license: str | None = None
    redistributable: bool | None = None
    note: str | None = None


@dataclass
class Source:
    id: str
    kind: str                       # github | url | local | string | site
    url: str | None = None
    license: str = "UNKNOWN"
    redistributable: bool = False
    include: list[str] = field(default_factory=lambda: ["**/*"])
    exclude: list[str] = field(default_factory=list)
    layout: str = "files"           # files | folder-book
    root: str = ""
    overrides: list[Override] = field(default_factory=list)
    notes: str = ""
    enabled: bool = True
    group: str = ""
    rate_limit_s: float = 1.0
    paths: list[str] = field(default_factory=list)
    strings: list[str] = field(default_factory=list)
    author: str | None = None


def load_sources(root: Path) -> list[Source]:
    cfg = tomllib.loads((root / "sources.toml").read_text(encoding="utf-8"))
    out = []
    for s in cfg.get("source", []):
        ov = [Override(**o) for o in s.pop("overrides", [])]
        out.append(Source(overrides=ov, **s))
    return out
