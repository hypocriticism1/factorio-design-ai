"""Integration checks against the real collected corpus (skipped when it has not been built)."""
import json
from pathlib import Path

import pytest

from factorio_design.parsers.books import iter_leaves
from factorio_design.parsers.codec import decode
from factorio_design.storage.db import connect, search

ROOT = Path(__file__).resolve().parents[1]
PUBLIC_DB = ROOT / "data" / "catalog" / "catalog.sqlite"
BOOKS = ROOT / "exports" / "books"

pytestmark = pytest.mark.skipif(not PUBLIC_DB.exists(), reason="run `factorio-design pipeline` first")


def test_public_catalog_counts():
    con = connect(PUBLIC_DB)
    n = con.execute("SELECT COUNT(*) FROM blueprints WHERE duplicate_of IS NULL AND status IN "
                    "('STATIC_VALID','GAME_IMPORT_VERIFIED')").fetchone()[0]
    assert n >= 100, "minimum goal: 100 unique valid blueprints"
    # nothing non-redistributable leaked into the public DB
    assert con.execute("SELECT COUNT(*) FROM blueprints WHERE redistributable=0").fetchone()[0] == 0
    assert con.execute("SELECT COUNT(*) FROM occurrences WHERE redistributable=0").fetchone()[0] == 0
    assert search(con, category="belt-balancer")
    assert search(con, item="electronic-circuit")


def test_every_exported_book_decodes_and_matches_manifest():
    manifest = json.loads((ROOT / "reports" / "export_manifest.json").read_text())
    total = 0
    for entry in manifest:
        if not entry.get("blueprints"):
            continue
        n = 0
        for f in entry["file"]:
            obj = decode(Path(f).read_text() if Path(f).is_absolute() else (ROOT / f).read_text())
            assert "blueprint_book" in obj
            n += sum(1 for l in iter_leaves(obj) if l.kind == "blueprint")
        assert n == entry["blueprints"], entry["file"]
        total += n
    assert total > 0
    for name in ("smelting", "circuits", "belt-balancers", "railway", "power", "vanilla-master-book"):
        assert (BOOKS / f"{name}.txt").exists(), name


def test_books_do_not_mix_formats():
    for f in BOOKS.rglob("*.txt"):
        obj = decode(f.read_text())
        majors = {(l.body.get("version") or l.inherited_version) >> 48 for l in iter_leaves(obj)}
        assert len(majors) == 1, f


def test_top_level_books_hold_only_game_verified_designs():
    con = connect(PUBLIC_DB)
    status = dict(con.execute("SELECT id, status FROM blueprints"))
    from factorio_design.parsers.normalize import h_norm
    from factorio_design.parsers.versions import GameVersion
    for f in BOOKS.glob("*.txt"):
        for leaf in iter_leaves(decode(f.read_text())):
            v = GameVersion.from_int(leaf.body.get("version") or leaf.inherited_version)
            assert status["bp-" + h_norm(leaf.body, v)[:20]] in ("GAME_IMPORT_VERIFIED", "SIMULATION_VERIFIED"), f
