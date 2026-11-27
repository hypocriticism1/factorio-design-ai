import copy
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))

from factorio_design.config import Paths  # noqa: E402
from factorio_design.parsers.versions import GameVersion  # noqa: E402

V20 = GameVersion(2, 0, 77, 0).to_int()
V11 = GameVersion(1, 1, 87, 0).to_int()


def bp(entities, version=V20, label="t", **extra):
    ents = []
    for i, e in enumerate(entities, 1):
        e = copy.deepcopy(e)
        e.setdefault("entity_number", i)
        ents.append(e)
    return {"blueprint": {"item": "blueprint", "label": label, "entities": ents, "version": version, **extra}}


def ent(name, x, y, **kw):
    return {"name": name, "position": {"x": x, "y": y}, **kw}


BALANCER = [ent("transport-belt", 0.5, 0.5, direction=8), ent("transport-belt", 1.5, 0.5, direction=8),
            ent("splitter", 1.0, 1.5, direction=8), ent("transport-belt", 0.5, 2.5, direction=8),
            ent("transport-belt", 1.5, 2.5, direction=8), ent("splitter", 1.0, 3.5, direction=8)]


@pytest.fixture
def project(tmp_path, monkeypatch):
    """Empty project root with a string source; returns Paths."""
    (tmp_path / "pyproject.toml").write_text("[project]\nname='x'\n")
    (tmp_path / "sources.toml").write_text("")
    monkeypatch.setenv("FDA_HOME", str(tmp_path))
    return Paths(tmp_path).ensure()
