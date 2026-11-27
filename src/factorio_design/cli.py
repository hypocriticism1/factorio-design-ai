"""factorio-design command line interface."""
from __future__ import annotations

import argparse
import json
import sys
import time

from .config import Paths, load_sources, project_root


def _paths() -> Paths:
    return Paths(project_root()).ensure()


def cmd_collect(args):
    from .collectors.sources import collect_source
    from .pipeline import register_sources
    from .storage.db import connect
    paths = _paths()
    sources = [s for s in load_sources(paths.root) if s.enabled]
    if args.source and args.source != "all":
        sources = [s for s in sources if s.group == args.source or s.id == args.source]
        if not sources:
            sys.exit(f"no source or group named {args.source!r}")
    results = {}
    for s in sources:
        t = time.time()
        r = collect_source(s, paths, refresh=args.refresh)
        results[s.id] = r
        print(f"[collect] {s.id:28s} {r['status']:8s} files={r['files_seen']:5d} unchanged={r['files_unchanged']:5d} "
              f"strings={r['strings_found']:6d} new={r['added']:6d} ({time.time() - t:.1f}s) {r['message'][:90]}")
    register_sources(connect(paths.db), load_sources(paths.root), results)
    (paths.logs / "last_collect.json").write_text(json.dumps(results, indent=1, ensure_ascii=False))
    return results


def cmd_add(args):
    from .collectors.sources import collect_string
    paths = _paths()
    s = args.string if args.string != "-" else sys.stdin.read()
    added = collect_string(paths, s, args.source_id, args.license, args.redistributable, args.author)
    print("added" if added else "already present")


def cmd_analyze(args):
    from .pipeline import analyze_all
    r = analyze_all(_paths(), force=args.force)
    print("[analyze]", json.dumps(r))
    return r


def cmd_validate(args):
    from .pipeline import validate_all
    r = validate_all(_paths(), game=not args.no_game)
    print("[validate]", json.dumps(r))
    return r


def cmd_dedup(args):
    from .pipeline import deduplicate
    r = deduplicate(_paths())
    print("[deduplicate]", json.dumps(r))
    return r


def cmd_search(args):
    from .storage.db import connect, search
    paths = _paths()
    con = connect(paths.db if not args.public else paths.public_db)
    rows = search(con, item=args.item, category=args.category, text=args.text, edition=args.edition,
                  valid_only=not args.include_invalid, limit=args.limit)
    for r in rows:
        out = r.get("theoretical_output") or {}
        top = ", ".join(f"{k}:{v:.1f}/min" for k, v in sorted(out.items(), key=lambda kv: -kv[1])[:3])
        print(f"{r['id']}  {r['edition']:9s} {r['primary_category']:16s} {r['width']:>4}x{r['height']:<4} "
              f"ents={r['entity_count']:<6} {(r['label'] or '')[:40]:40s} {top}")
        if args.strings:
            print("   ", r["string"][:120] + ("..." if len(r["string"]) > 120 else ""))
    print(f"-- {len(rows)} result(s)")


def cmd_export(args):
    from .exporters.books import BOOKS, export_books, export_individual
    from .pipeline import build_public, write_normalized
    paths = _paths()
    cats = None
    if args.category:
        cats = [c for c in BOOKS if c == args.category or args.category in BOOKS[c]["cats"]]
        if not cats:
            sys.exit(f"unknown export category {args.category!r}; choose from {', '.join(BOOKS)}")
    rep = export_books(paths, categories=cats, master=args.master_book or not args.category,
                       include_local=getattr(args, "include_local", False))
    for r in rep:
        if r.get("blueprints"):
            print(f"[export] {r['blueprints']:5d} bp  {r['bytes'] / 1e6:7.2f} MB  redecode_ok={r['redecode_ok']}  "
                  f"{', '.join(x.split('exports/')[-1] for x in r['file'])}")
        else:
            print(f"[export]     0 bp  (skipped: {r.get('skipped')}) {r['file'][0].split('exports/')[-1]}")
    if not args.category and not getattr(args, "include_local", False):
        n = export_individual(paths)
        print(f"[export] individual blueprints: {n}")
        print("[export] public catalog:", build_public(paths))
        print("[export] normalized:", write_normalized(paths))


def cmd_purge(args):
    from .pipeline import purge_source
    print("[purge]", json.dumps(purge_source(_paths(), args.source)))


def cmd_stats(args):
    from .pipeline import stats
    print(json.dumps(stats(_paths()), indent=1, ensure_ascii=False))


def cmd_pipeline(args):
    t = time.time()
    if not args.skip_collect:
        cmd_collect(argparse.Namespace(source=args.source, refresh=args.refresh))
    cmd_analyze(argparse.Namespace(force=False))
    cmd_validate(argparse.Namespace(no_game=args.no_game))
    cmd_dedup(argparse.Namespace())
    cmd_export(argparse.Namespace(category=None, master_book=True, include_local=False))
    if args.include_local:
        cmd_export(argparse.Namespace(category=None, master_book=True, include_local=True))
    print(f"[pipeline] done in {time.time() - t:.0f}s")


def main(argv=None):
    p = argparse.ArgumentParser(prog="factorio-design", description="Factorio blueprint library builder (Phase 1)")
    sub = p.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("collect", help="collect raw blueprint strings")
    g = c.add_mutually_exclusive_group(required=True)
    g.add_argument("--all", dest="source", action="store_const", const="all")
    g.add_argument("--source", help="group (github, factorio-prints, local, generated) or source id")
    c.add_argument("--refresh", action="store_true", help="fetch upstream changes for git sources")
    c.set_defaults(fn=cmd_collect)
    a = sub.add_parser("add", help="add a blueprint string directly ('-' reads stdin)")
    a.add_argument("string")
    a.add_argument("--source-id", default="manual")
    a.add_argument("--license", default="UNKNOWN")
    a.add_argument("--author")
    a.add_argument("--redistributable", action="store_true")
    a.set_defaults(fn=cmd_add)
    an = sub.add_parser("analyze", help="decode, analyse and classify collected strings")
    an.add_argument("--all", action="store_true", help="(default) analyse everything not analysed yet")
    an.add_argument("--force", action="store_true")
    an.set_defaults(fn=cmd_analyze)
    v = sub.add_parser("validate", help="run schema/static/game validation stages")
    v.add_argument("--all", action="store_true")
    v.add_argument("--no-game", action="store_true", help="skip the Factorio headless stage")
    v.set_defaults(fn=cmd_validate)
    d = sub.add_parser("deduplicate", help="5-level duplicate detection")
    d.set_defaults(fn=cmd_dedup)
    s = sub.add_parser("search", help="search the catalogue")
    s.add_argument("--item")
    s.add_argument("--category")
    s.add_argument("--text")
    s.add_argument("--edition", choices=["vanilla", "space-age", "legacy", "modded"])
    s.add_argument("--include-invalid", action="store_true")
    s.add_argument("--public", action="store_true", help="search the redistributable catalogue")
    s.add_argument("--strings", action="store_true")
    s.add_argument("--limit", type=int, default=30)
    s.set_defaults(fn=cmd_search)
    e = sub.add_parser("export", help="write game-ready blueprint books")
    e.add_argument("--category")
    e.add_argument("--master-book", action="store_true")
    e.add_argument("--include-local", action="store_true",
                   help="also use local-only (non-redistributable) data; writes to .local/exports/books")
    e.set_defaults(fn=cmd_export)
    pu = sub.add_parser("purge", help="remove one source's collected data so it can be re-collected")
    pu.add_argument("--source", required=True)
    pu.set_defaults(fn=cmd_purge)
    st = sub.add_parser("stats", help="catalogue statistics")
    st.set_defaults(fn=cmd_stats)
    pl = sub.add_parser("pipeline", help="collect -> analyze -> validate -> deduplicate -> export")
    pl.add_argument("--source", default="all")
    pl.add_argument("--refresh", action="store_true")
    pl.add_argument("--skip-collect", action="store_true")
    pl.add_argument("--no-game", action="store_true")
    pl.add_argument("--include-local", action="store_true", help="also build personal books from local-only data")
    pl.set_defaults(fn=cmd_pipeline)
    args = p.parse_args(argv)
    args.fn(args)


if __name__ == "__main__":
    main()
