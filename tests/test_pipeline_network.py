import io
import json
import sqlite3
import urllib.error
from pathlib import Path

import pytest

from conftest import BALANCER, V20, bp, ent
from factorio_design.collectors.base import HttpClient, PolicyRefused, extract_from_json, extract_strings
from factorio_design.collectors.sources import collect_source
from factorio_design.config import Paths, Source
from factorio_design.exporters.books import export_books
from factorio_design.parsers.books import iter_leaves
from factorio_design.parsers.codec import decode, encode
from factorio_design.pipeline import analyze_all, build_public, deduplicate, stats, validate_all
from factorio_design.storage.db import connect, search


def _shift(entities, dx, dy):
    return [dict(e, position={"x": e["position"]["x"] + dx, "y": e["position"]["y"] + dy}) for e in entities]


def circuit_block():
    from factorio_design.adapters.simple_generator import SimpleCircuitGenerator
    return SimpleCircuitGenerator().build(1)


def make_sources(project: Paths):
    book = {"blueprint_book": {"label": "lib", "version": V20, "blueprints": [
        dict(bp(BALANCER, label="balancer A"), index=0),
        dict(bp(_shift(BALANCER, 20, 0), label="balancer A moved"), index=1),
        dict(circuit_block(), index=2),
        dict(bp([ent("logistic-train-stop", 1, 1)], label="modded"), index=3)]}}
    strings = [encode(book), encode(bp(BALANCER, label="same as A")), "0eNnot-a-blueprint"]
    return Source(id="t", kind="string", strings=strings, license="CC0-1.0", redistributable=True, group="test"), strings


def run_all(project):
    src, strings = make_sources(project)
    r1 = collect_source(src, project)
    a = analyze_all(project, log=lambda *x: None)
    v = validate_all(project, game=True, log=lambda *x: None)
    d = deduplicate(project, log=lambda *x: None)
    return src, r1, a, v, d


def test_full_pipeline(project):
    src, r1, a, v, d = run_all(project)
    assert r1["added"] == 3
    assert a["decode_failed"] == 1 and a["blueprints_new"] == 4
    assert v["STATIC_VALID"] == 3 and v["FAILED"] == 1
    assert v.get("game_NOT_RUN") == 3  # no Factorio binary: never claimed as verified
    assert d["L3_translation_duplicates"] == 1  # moved balancer merged into canonical
    con = connect(project.db)
    # provenance preserved after dedup: canonical balancer has 2 occurrences, duplicate keeps its own
    canon = con.execute("SELECT id FROM blueprints WHERE label='balancer A'").fetchone()[0]
    assert con.execute("SELECT COUNT(*) FROM occurrences WHERE bp_id=?", (canon,)).fetchone()[0] == 2
    dup = con.execute("SELECT id, duplicate_of FROM blueprints WHERE duplicate_of IS NOT NULL").fetchone()
    assert dup[1] == canon
    assert con.execute("SELECT COUNT(*) FROM occurrences WHERE bp_id=?", (dup[0],)).fetchone()[0] == 1
    # quarantine written
    q = (project.quarantine / "decode_failures.jsonl").read_text()
    assert "0eNnot-a-blueprint" in q
    # search
    rows = search(con, item="electronic-circuit")
    assert len(rows) == 1 and rows[0]["theoretical_output"]["electronic-circuit"] == 180.0
    assert len(search(con, category="belt-balancer")) == 1
    assert len(search(con, text="balancer")) == 1
    assert stats(project)["unique_static_valid"] == 2
    # stage results stored separately
    stages = dict(con.execute("SELECT stage, result FROM validations WHERE bp_id=?", (canon,)).fetchall())
    assert stages == {"DECODED": "PASS", "SCHEMA_VALID": "PASS", "STATIC_VALID": "PASS",
                      "GAME_IMPORT_VERIFIED": "NOT_RUN", "SIMULATION_VERIFIED": "NOT_RUN"}


def test_export_books_and_redecode(project, monkeypatch):
    import factorio_design.exporters.books as books
    run_all(project)
    # with fewer than MIN_NATIVE_ROWS 2.0 designs the top level uses the (empty) 1.1 pool
    assert not [r for r in export_books(project) if r.get("blueprints") and r.get("edition") != "generated"]
    monkeypatch.setattr(books, "MIN_NATIVE_ROWS", 1)
    rep = export_books(project)
    files = {Path(f).name: r for r in rep for f in r["file"] if r.get("blueprints") and r["validation"] == "static-only"}
    assert all("unverified" in f for r in rep if r.get("blueprints") for f in r["file"])  # nothing game-verified yet
    assert "belt-balancers.txt" in files and "circuits.txt" in files and "vanilla-master-book.txt" in files
    assert files["vanilla-master-book.txt"]["blueprints"] == 2   # duplicate + modded design excluded
    assert all(r.get("redecode_ok", True) for r in rep)
    s = (project.exports / "books" / "unverified" / "circuits.txt").read_text()
    leaves = list(iter_leaves(decode(s)))
    assert len(leaves) == 1 and leaves[0].body["entities"]
    pub = build_public(project)
    assert pub["public_blueprints"] == 4
    cat = json.loads((project.catalog / "catalog.json").read_text())
    assert all("string" not in c for c in cat) and all(c["occurrences"] for c in cat)


def test_rerun_is_incremental(project):
    src, strings = make_sources(project)
    collect_source(src, project)
    r2 = collect_source(src, project)
    assert r2["added"] == 0 and r2["duplicate_raw_skipped"] == 3
    analyze_all(project, log=lambda *x: None)
    a2 = analyze_all(project, log=lambda *x: None)
    assert a2.get("raw_processed", 0) == 0 and a2["raw_skipped_already_analyzed"] == 3


def test_local_files_and_checkpoint(project, tmp_path):
    inbox = project.root / "inbox"
    inbox.mkdir()
    (inbox / "a.txt").write_text("my blueprint:\n" + encode(bp(BALANCER)) + "\nend")
    (inbox / "b.json").write_text(json.dumps(bp(BALANCER, label="json one")))
    src = Source(id="inbox", kind="local", paths=["inbox/*"], license="UNKNOWN", redistributable=False)
    r = collect_source(src, project)
    assert r["added"] == 2 and r["strings_found"] == 2
    r = collect_source(src, project)
    assert r["files_unchanged"] == 2
    assert (project.raw_local / "inbox" / "strings.jsonl").exists()
    assert not (project.raw_public / "inbox").exists()   # local-only never in public store


def test_extract_strings():
    s = encode(bp(BALANCER))
    text = f"look: `{s}` and also {s[:10]}"
    assert extract_strings(text) == [s]
    # fake '0eN' inside another base64 run is not extracted
    assert extract_strings("AAAA" + s) == []
    assert extract_from_json(json.dumps({"x": [bp(BALANCER)]}))


# --------------------------------------------------------------- network

class FakeResp(io.BytesIO):
    def __init__(self, status, body=b"", headers=None):
        super().__init__(body)
        self.status = status
        self.headers = headers or {}

    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False


class FakeOpener:
    def __init__(self, script):
        self.script = script
        self.calls = []

    def open(self, req, timeout=None):
        self.calls.append(req.full_url)
        handler = self.script[req.full_url]
        item = handler.pop(0) if isinstance(handler, list) else handler
        if isinstance(item, Exception):
            raise item
        status, body, headers = item
        if status >= 400:
            raise urllib.error.HTTPError(req.full_url, status, "x", headers, io.BytesIO(body))
        return FakeResp(status, body, headers)


def client(project, script):
    c = HttpClient(project, rate_limit_s=0, retries=3, backoff=1.0, opener=FakeOpener(script))
    c.sleep = lambda s: None
    return c


def test_retry_then_success_and_cache(project):
    url = "https://ex.test/bp.txt"
    s = encode(bp(BALANCER))
    c = client(project, {"https://ex.test/robots.txt": (200, b"User-agent: *\nAllow: /\n", {}),
                         url: [urllib.error.URLError("reset"), (503, b"", {"Retry-After": "1"}),
                               (200, s.encode(), {"ETag": "abc"}), (304, b"", {})]})
    assert c.get(url).decode() == s
    assert c.get(url).decode() == s   # served from cache after 304
    assert c.opener.calls.count(url) == 4


def test_give_up_after_retries(project):
    url = "https://ex.test/x"
    c = client(project, {"https://ex.test/robots.txt": (200, b"", {}), url: urllib.error.URLError("down")})
    with pytest.raises(ConnectionError):
        c.get(url)


def test_policy_refusals(project):
    c = client(project, {"https://a.test/robots.txt": (200, b"User-agent: ClaudeBot\nDisallow: /\n", {}),
                         "https://b.test/robots.txt": (200, b"User-agent: *\nContent-Signal: search=yes, ai-train=no\nAllow: /\n", {}),
                         "https://c.test/robots.txt": (200, b"", {}), "https://c.test/p": (403, b"", {})})
    with pytest.raises(PolicyRefused, match="robots"):
        c.get("https://a.test/p")
    with pytest.raises(PolicyRefused, match="ai-train"):
        c.get("https://b.test/p")
    with pytest.raises(PolicyRefused, match="403"):
        c.get("https://c.test/p")


def test_site_source_refused_is_logged(project):
    src = Source(id="site", kind="site", url="https://b.test/")
    c = client(project, {"https://b.test/robots.txt": (200, b"Content-Signal: ai-train=no\n", {})})
    r = collect_source(src, project, http=c)
    assert r["status"] == "refused"
    log = (project.logs / "collect-errors.jsonl").read_text()
    assert "ai-train" in log
