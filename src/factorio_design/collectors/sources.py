"""Concrete collectors: github, url, local, string, site (policy-gated)."""
from __future__ import annotations

import fnmatch
import hashlib
import json
import subprocess
from pathlib import Path

from ..config import Paths, Source
from ..parsers.codec import looks_like_blueprint_string
from .base import (HttpClient, PolicyRefused, RawRecord, RawStore, author_from_path, extract_from_json,
                   extract_strings, now_iso, raw_id_of)

TEXT_EXT = {".txt", ".md", ".json", ".bp", ".b64", ".blueprint", ".py", ".lua", ".rst", ".yml", ".yaml", ".html", ""}
MAX_FILE_BYTES = 64 * 1024 * 1024


def _match(path: str, patterns: list[str]) -> bool:
    return any(fnmatch.fnmatchcase(path, p) or fnmatch.fnmatchcase(path, p.replace("**/", "")) for p in patterns)


def _license_for(src: Source, rel: str) -> tuple[str, bool, str | None]:
    lic, red, note = src.license, src.redistributable, None
    for o in src.overrides:
        if _match(rel, [o.glob]):
            lic = o.license or lic
            red = o.redistributable if o.redistributable is not None else red
            note = o.note
    return lic, red, note


def git_sync(url: str, dest: Path, refresh: bool, log) -> str | None:
    """Shallow-clone or (with refresh) fast-forward a public repo. Returns HEAD sha."""
    try:
        if not (dest / ".git").exists():
            dest.parent.mkdir(parents=True, exist_ok=True)
            subprocess.run(["git", "clone", "-q", "--depth", "1", url, str(dest)], check=True, timeout=1800,
                           capture_output=True, text=True)
        elif refresh:
            subprocess.run(["git", "-C", str(dest), "fetch", "-q", "--depth", "1", "origin"], check=True,
                           timeout=1800, capture_output=True, text=True)
            subprocess.run(["git", "-C", str(dest), "reset", "-q", "--hard", "FETCH_HEAD"], check=True,
                           timeout=300, capture_output=True, text=True)
        r = subprocess.run(["git", "-C", str(dest), "rev-parse", "HEAD"], capture_output=True, text=True, timeout=60)
        return r.stdout.strip() or None
    except (subprocess.SubprocessError, OSError) as e:
        log("git", f"{url}: {getattr(e, 'stderr', '') or e}")
        return None if not (dest / ".git").exists() else "UNKNOWN"


def strings_from_file(p: Path) -> list[str]:
    data = p.read_bytes()
    text = data.decode("utf-8", "replace")
    if p.suffix == ".json":
        found = extract_from_json(text)
        if found:
            return found
    if p.suffix == ".b64" and not text.strip().startswith("0"):
        cand = "0" + "".join(text.split())
        if looks_like_blueprint_string(cand):
            return [cand]
    return extract_strings(text)


def collect_tree(src: Source, base: Path, store: RawStore, url_prefix: str | None, revision: str | None,
                 stats: dict):
    root = base / src.root if src.root else base
    books = {}
    for p in sorted(root.rglob("*")):
        if not p.is_file() or ".git" in p.parts:
            continue
        rel = p.relative_to(base).as_posix()
        if not _match(rel, src.include) or _match(rel, src.exclude):
            continue
        if p.suffix.lower() not in TEXT_EXT or p.stat().st_size > MAX_FILE_BYTES:
            continue
        relroot = p.relative_to(root)
        if src.layout == "folder-book" and p.name in ("_intro_", "_metadata.json"):
            try:
                books["/".join(relroot.parent.parts)] = json.loads(p.read_text(encoding="utf-8"))
            except Exception as e:
                store.error(rel, f"bad _intro_: {e}")
            continue
        digest = hashlib.sha1(p.read_bytes()).hexdigest()
        stats["files_seen"] += 1
        if store.seen_unchanged(rel, digest):
            stats["files_unchanged"] += 1
            continue
        try:
            found = strings_from_file(p)
        except Exception as e:  # pragma: no cover - IO problems
            store.error(rel, str(e))
            continue
        lic, red, note = _license_for(src, rel)
        book_path = list(relroot.parent.parts) if src.layout == "folder-book" else []
        author, asrc = (src.author, "source-config") if src.author else author_from_path(list(relroot.parts))
        for s in found:
            rec = RawRecord(raw_id=raw_id_of(s), source_id=src.id, origin_path=rel,
                            origin_url=(f"{url_prefix}/blob/{revision}/{rel}" if url_prefix and revision else src.url),
                            book_path=book_path, author=author, author_source=asrc, license=lic, redistributable=red,
                            collected_at=now_iso(), string=s,
                            extra={"revision": revision, "license_note": note, "file_name": p.stem})
            store.add(rec)
        stats["strings_found"] += len(found)
        store.mark(rel, digest)
    if books:
        out = (store.public_file.parent if src.redistributable else store.local_file.parent)
        out.mkdir(parents=True, exist_ok=True)
        (out / "folder_books.json").write_text(json.dumps(books, ensure_ascii=False, indent=1))


def collect_source(src: Source, paths: Paths, refresh: bool = False, http: HttpClient | None = None) -> dict:
    store = RawStore(paths, src.id)
    stats = {"source": src.id, "kind": src.kind, "files_seen": 0, "files_unchanged": 0, "strings_found": 0,
             "status": "ok", "message": ""}
    try:
        if src.kind == "github":
            dest = paths.git_cache / src.url.rstrip("/").split("github.com/")[-1].replace("/", "_")
            rev = git_sync(src.url, dest, refresh, store.error)
            if rev is None:
                stats.update(status="error", message="clone failed (see error log)")
            else:
                stats["revision"] = rev
                collect_tree(src, dest, store, src.url.rstrip("/"), rev, stats)
        elif src.kind == "local":
            for pattern in src.paths:
                base = paths.root
                for p in sorted(base.glob(pattern)) if not Path(pattern).is_absolute() else [Path(pattern)]:
                    if p.is_file():
                        tmp = Source(**{**src.__dict__, "include": ["**/*"], "root": ""})
                        _collect_single_file(tmp, p, store, stats, base)
        elif src.kind == "string":
            lic, red = src.license, src.redistributable
            for i, s in enumerate(src.strings):
                s = "".join(s.split())
                store.add(RawRecord(raw_id_of(s), src.id, f"inline[{i}]", None, [], src.author,
                                    "source-config" if src.author else None, lic, red, now_iso(), s))
                stats["strings_found"] += 1
        elif src.kind in ("url", "site"):
            http = http or HttpClient(paths, rate_limit_s=src.rate_limit_s)
            ok, why = http.policy(src.url)
            if not ok:
                stats.update(status="refused", message=why)
                store.error(src.url, "policy: " + why)
            elif src.kind == "url":
                body = http.get(src.url).decode("utf-8", "replace")
                found = extract_strings(body) or extract_from_json(body)
                for s in found:
                    store.add(RawRecord(raw_id_of(s), src.id, src.url, src.url, [], src.author,
                                        "source-config" if src.author else None, src.license, src.redistributable,
                                        now_iso(), s))
                stats["strings_found"] = len(found)
            else:
                stats.update(status="skipped", message="site collector requires an allowed public API; none configured")
        else:
            stats.update(status="error", message=f"unknown kind {src.kind}")
    except PolicyRefused as e:
        stats.update(status="refused", message=str(e))
        store.error(src.url or src.id, "policy: " + str(e))
    except Exception as e:
        stats.update(status="error", message=f"{type(e).__name__}: {e}")
        store.error(src.url or src.id, f"{type(e).__name__}: {e}")
    store.save_checkpoint()
    stats["added"] = store.added
    stats["duplicate_raw_skipped"] = store.skipped_dupe
    return stats


def _collect_single_file(src: Source, p: Path, store: RawStore, stats: dict, base: Path):
    rel = p.resolve().as_posix()
    try:
        rel = p.resolve().relative_to(base.resolve()).as_posix()
    except ValueError:
        pass
    digest = hashlib.sha1(p.read_bytes()).hexdigest()
    stats["files_seen"] += 1
    if store.seen_unchanged(rel, digest):
        stats["files_unchanged"] += 1
        return
    found = strings_from_file(p)
    lic, red, note = _license_for(src, rel)
    author, asrc = (src.author, "source-config") if src.author else author_from_path([p.name])
    for s in found:
        store.add(RawRecord(raw_id_of(s), src.id, rel, None, [], author, asrc, lic, red, now_iso(), s,
                            {"file_name": p.stem, "license_note": note}))
    stats["strings_found"] += len(found)
    store.mark(rel, digest)


def collect_string(paths: Paths, s: str, source_id: str = "manual", license: str = "UNKNOWN",
                   redistributable: bool = False, author: str | None = None) -> bool:
    store = RawStore(paths, source_id)
    s = "".join(s.split())
    return store.add(RawRecord(raw_id_of(s), source_id, "cli-input", None, [], author,
                               "user" if author else None, license, redistributable, now_iso(), s))
