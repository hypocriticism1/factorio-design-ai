"""SQLite catalogue.

Two databases are produced:
  .local/catalog.sqlite      - everything collected (including local-only sources)
  data/catalog/catalog.sqlite - redistributable subset (built by `export_public`)
"""
from __future__ import annotations

import json
import sqlite3
import zlib
from pathlib import Path

SCHEMA = """
PRAGMA journal_mode=WAL;
CREATE TABLE IF NOT EXISTS sources(
  source_id TEXT PRIMARY KEY, kind TEXT, grp TEXT, url TEXT, license TEXT, redistributable INT,
  notes TEXT, last_status TEXT, last_message TEXT, last_run TEXT, revision TEXT);
CREATE TABLE IF NOT EXISTS raw_strings(
  raw_id TEXT PRIMARY KEY, source_id TEXT, origin_path TEXT, origin_url TEXT, book_path TEXT,
  author TEXT, author_source TEXT, license TEXT, redistributable INT, collected_at TEXT,
  kind TEXT, decoded INT, error_stage TEXT, error TEXT, n_blueprints INT, n_books INT, n_planners INT,
  game_version TEXT, string_len INT);
CREATE TABLE IF NOT EXISTS books(raw_id TEXT PRIMARY KEY, tree TEXT);
CREATE TABLE IF NOT EXISTS blueprints(
  id TEXT PRIMARY KEY, label TEXT, description TEXT, game_version TEXT, version_int INT, version_family TEXT,
  edition TEXT, dlc_required TEXT, mods_required TEXT, unknown_names TEXT,
  products TEXT, recipes TEXT, machines TEXT, belts TEXT, inserters TEXT, modules TEXT, beacons TEXT,
  qualities TEXT, technologies TEXT, entities TEXT, entity_count INT, tile_count INT,
  width INT, height INT, bbox_area INT, occupied_area INT, build_items TEXT,
  theoretical_output TEXT, theoretical_input TEXT, throughput_kind TEXT, measured_output TEXT, throughput_notes TEXT,
  estimated_power_kw REAL, wire_count INT, has_trains INT, has_schedules INT,
  primary_category TEXT, categories TEXT, category_reasons TEXT,
  status TEXT, failed_stage TEXT,
  h_norm TEXT, h_shift TEXT, h_pose TEXT, features TEXT, duplicate_of TEXT,
  redistributable INT, licenses TEXT, generated INT DEFAULT 0,
  string TEXT, normalized BLOB, first_seen TEXT, interfaces TEXT);
CREATE TABLE IF NOT EXISTS occurrences(
  bp_id TEXT, raw_id TEXT, source_id TEXT, origin_url TEXT, origin_path TEXT, book_path TEXT,
  index_path TEXT, label TEXT, author TEXT, author_source TEXT, license TEXT, redistributable INT, collected_at TEXT,
  PRIMARY KEY(bp_id, raw_id, index_path));
CREATE TABLE IF NOT EXISTS validations(
  bp_id TEXT, stage TEXT, result TEXT, detail TEXT, checked_at TEXT, PRIMARY KEY(bp_id, stage));
CREATE TABLE IF NOT EXISTS dedup(
  bp_id TEXT, level INT, method TEXT, group_key TEXT, canonical_id TEXT, relation TEXT, score REAL,
  PRIMARY KEY(bp_id, level, canonical_id));
CREATE INDEX IF NOT EXISTS ix_bp_cat ON blueprints(primary_category);
CREATE INDEX IF NOT EXISTS ix_bp_shift ON blueprints(h_shift);
CREATE INDEX IF NOT EXISTS ix_bp_pose ON blueprints(h_pose);
CREATE INDEX IF NOT EXISTS ix_occ_raw ON occurrences(raw_id);
CREATE VIRTUAL TABLE IF NOT EXISTS bp_fts USING fts5(id UNINDEXED, label, description, products, categories, book_path,
  tokenize='trigram');
"""

JSON_COLS = {"dlc_required", "mods_required", "unknown_names", "products", "recipes", "machines", "belts", "inserters",
             "modules", "beacons", "qualities", "technologies", "entities", "build_items", "theoretical_output",
             "theoretical_input", "measured_output", "throughput_notes", "categories", "category_reasons", "features",
             "licenses", "interfaces"}


def connect(path) -> sqlite3.Connection:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    con = sqlite3.connect(str(path))
    con.row_factory = sqlite3.Row
    con.executescript(SCHEMA)
    if "interfaces" not in [r[1] for r in con.execute("PRAGMA table_info(blueprints)")]:
        con.execute("ALTER TABLE blueprints ADD COLUMN interfaces TEXT")   # databases built before ②
    return con


def jdump(v) -> str:
    return json.dumps(v, ensure_ascii=False, sort_keys=True)


def pack(obj) -> bytes:
    return zlib.compress(json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode(), 6)


def unpack(b: bytes):
    return json.loads(zlib.decompress(b)) if b else None


def row_to_dict(row: sqlite3.Row) -> dict:
    d = dict(row)
    for k in list(d):
        if k in JSON_COLS and isinstance(d[k], str):
            try:
                d[k] = json.loads(d[k])
            except json.JSONDecodeError:
                pass
    d.pop("normalized", None)
    return d


def upsert_fts(con, bp_id: str):
    """FTS row shares the blueprint's rowid, so replacing it is an O(log n) keyed operation."""
    r = con.execute("SELECT rowid, label, description, products, categories FROM blueprints WHERE id=?",
                    (bp_id,)).fetchone()
    paths = " | ".join(x[0] or "" for x in con.execute("SELECT book_path FROM occurrences WHERE bp_id=?", (bp_id,)))
    con.execute("DELETE FROM bp_fts WHERE rowid=?", (r["rowid"],))
    con.execute("INSERT INTO bp_fts(rowid,id,label,description,products,categories,book_path) VALUES(?,?,?,?,?,?,?)",
                (r["rowid"], bp_id, r["label"] or "", r["description"] or "", r["products"] or "",
                 r["categories"] or "", paths))


def search(con, item: str | None = None, category: str | None = None, text: str | None = None,
           edition: str | None = None, valid_only: bool = True, limit: int = 50) -> list[dict]:
    q = "SELECT b.* FROM blueprints b WHERE b.duplicate_of IS NULL"
    args = []
    if valid_only:
        q += " AND b.status IN ('STATIC_VALID','GAME_IMPORT_VERIFIED','SIMULATION_VERIFIED')"
    if item:
        q += " AND EXISTS (SELECT 1 FROM json_each(b.products) WHERE value=?)"
        args.append(item)
    if category:
        q += " AND EXISTS (SELECT 1 FROM json_each(b.categories) WHERE value=?)"
        args.append(category)
    if edition:
        q += " AND b.edition=?"
        args.append(edition)
    if text:
        q += " AND b.id IN (SELECT id FROM bp_fts WHERE bp_fts MATCH ?)"
        args.append('"' + text.replace('"', '""') + '"')
    q += " ORDER BY b.entity_count DESC LIMIT ?"
    args.append(limit)
    return [row_to_dict(r) for r in con.execute(q, args)]
