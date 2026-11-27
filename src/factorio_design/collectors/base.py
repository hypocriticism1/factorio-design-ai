"""Shared collector infrastructure: raw store, checkpoints, error log, HTTP client.

HTTP client features: on-disk cache with ETag/Last-Modified revalidation, per-host rate
limit, exponential-backoff retry (honours Retry-After), robots.txt + Content-Signal policy
check. The client never tries to get around an access restriction: a disallow, a 401/403
or an `ai-train=no` signal stops collection from that site and is logged.
"""
from __future__ import annotations

import datetime as dt
import hashlib
import json
import re
import time
import urllib.error
import urllib.parse
import urllib.request
import urllib.robotparser
from dataclasses import asdict, dataclass, field
from pathlib import Path

from ..config import Paths
from ..parsers import fatul_format
from ..parsers.codec import BLUEPRINT_KINDS, encode

FATUL_STATS: dict = {}

USER_AGENT = "factorio-design-ai-collector/0.1 (+https://github.com/; research; respects robots.txt)"
UA_TOKENS = ("factorio-design-ai-collector", "ClaudeBot", "Claude-User", "anthropic-ai")
# zlib header 0x78 0x01/0x5E/0x9C/0xDA -> base64 "eA" "eF" "eJ" "eN"; require a non-base64 char before it
BP_RE = re.compile(r"(?<![A-Za-z0-9+/=])0e[AFJN][A-Za-z0-9+/]{16,}={0,2}(?![A-Za-z0-9+/=])")
WHOLE_RE = re.compile(r"^0e[AFJN][A-Za-z0-9+/=\s]+$")


def now_iso() -> str:
    return dt.datetime.now(dt.timezone.utc).replace(microsecond=0).isoformat()


@dataclass
class RawRecord:
    raw_id: str
    source_id: str
    origin_path: str
    origin_url: str | None
    book_path: list[str]
    author: str | None
    author_source: str | None
    license: str
    redistributable: bool
    collected_at: str
    string: str
    extra: dict = field(default_factory=dict)


class RawStore:
    """Append-only JSONL store of raw strings, split into public and local-only parts."""

    def __init__(self, paths: Paths, source_id: str):
        self.paths = paths
        self.source_id = source_id
        self.public_file = paths.raw_public / source_id / "strings.jsonl"
        self.local_file = paths.raw_local / source_id / "strings.jsonl"
        self.ckpt_file = paths.state / f"{source_id}.checkpoint.json"
        self.err_file = paths.logs / "collect-errors.jsonl"
        self.known: set[str] = set()
        for f in (self.public_file, self.local_file):
            if f.exists():
                for line in f.open(encoding="utf-8"):
                    try:
                        self.known.add(json.loads(line)["raw_id"])
                    except Exception:
                        pass
        self.checkpoint: dict = json.loads(self.ckpt_file.read_text()) if self.ckpt_file.exists() else {}
        self.added = 0
        self.skipped_dupe = 0

    def add(self, rec: RawRecord) -> bool:
        if rec.raw_id in self.known:
            self.skipped_dupe += 1
            return False
        f = self.public_file if rec.redistributable else self.local_file
        f.parent.mkdir(parents=True, exist_ok=True)
        with f.open("a", encoding="utf-8") as fh:
            fh.write(json.dumps(asdict(rec), ensure_ascii=False) + "\n")
        self.known.add(rec.raw_id)
        self.added += 1
        return True

    def seen_unchanged(self, key: str, digest: str) -> bool:
        return self.checkpoint.get(key) == digest

    def mark(self, key: str, digest: str):
        self.checkpoint[key] = digest

    def save_checkpoint(self):
        self.ckpt_file.parent.mkdir(parents=True, exist_ok=True)
        tmp = self.ckpt_file.with_suffix(".tmp")
        tmp.write_text(json.dumps(self.checkpoint, ensure_ascii=False, indent=0, sort_keys=True))
        tmp.replace(self.ckpt_file)

    def error(self, where: str, msg: str):
        self.err_file.parent.mkdir(parents=True, exist_ok=True)
        with self.err_file.open("a", encoding="utf-8") as fh:
            fh.write(json.dumps({"at": now_iso(), "source": self.source_id, "where": where, "error": msg},
                                ensure_ascii=False) + "\n")


def raw_id_of(s: str) -> str:
    return hashlib.sha256("".join(s.split()).encode()).hexdigest()


def extract_strings(text: str) -> list[str]:
    """Find blueprint exchange strings in arbitrary text (or a whole-file string)."""
    t = text.strip()
    if WHOLE_RE.match(t):
        return ["".join(t.split())]
    found = BP_RE.findall(text)
    return [f for f in found if len(f) >= 40]


def extract_from_json(text: str) -> list[str]:
    """A .json file may hold decoded blueprint JSON; re-encode it."""
    try:
        obj = json.loads(text)
    except Exception:
        return []
    out = []

    def walk(o, depth=0):
        if depth > 6:
            return
        if isinstance(o, dict):
            if any(k in o and isinstance(o[k], dict) for k in BLUEPRINT_KINDS):
                if fatul_format.is_fatul(o):  # brians-blueprints style JSON -> game JSON
                    o = fatul_format.convert(o, FATUL_STATS)
                else:
                    o = {k: v for k, v in o.items() if k != "index"}
                out.append(encode(o))
                return
            for v in o.values():
                walk(v, depth + 1)
        elif isinstance(o, list):
            for v in o[:10000]:
                walk(v, depth + 1)
        elif isinstance(o, str) and o.startswith("0e"):
            out.extend(extract_strings(o))
    walk(obj)
    return out


# ---------------------------------------------------------------- HTTP

class PolicyRefused(Exception):
    pass


class HttpClient:
    def __init__(self, paths: Paths, rate_limit_s: float = 1.0, retries: int = 4, backoff: float = 1.5,
                 timeout: float = 30.0, opener=None):
        self.cache_dir = paths.http_cache
        self.cache_dir.mkdir(parents=True, exist_ok=True)
        self.rate = rate_limit_s
        self.retries = retries
        self.backoff = backoff
        self.timeout = timeout
        self._last: dict[str, float] = {}
        self._robots: dict[str, tuple] = {}
        self.opener = opener or urllib.request.build_opener()
        self.sleep = time.sleep

    def _wait(self, host: str):
        last = self._last.get(host)
        if last is not None:
            delta = time.monotonic() - last
            if delta < self.rate:
                self.sleep(self.rate - delta)
        self._last[host] = time.monotonic()

    def _raw_get(self, url: str, headers: dict) -> tuple[int, dict, bytes]:
        req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT, **headers})
        try:
            with self.opener.open(req, timeout=self.timeout) as r:
                return r.status, dict(r.headers), r.read()
        except urllib.error.HTTPError as e:
            return e.code, dict(e.headers or {}), e.read() if hasattr(e, "read") else b""

    def policy(self, url: str) -> tuple[bool, str]:
        """Check robots.txt (all our UA tokens) and Content-Signal ai-train."""
        u = urllib.parse.urlsplit(url)
        base = f"{u.scheme}://{u.netloc}"
        if base not in self._robots:
            try:
                status, _, body = self._get_with_retry(base + "/robots.txt", use_cache=True, check_policy=False)
                text = body.decode("utf-8", "replace") if status == 200 else ""
            except Exception as e:  # network failure: be conservative
                self._robots[base] = (None, f"robots.txt unreachable: {e}")
                return False, self._robots[base][1]
            rp = urllib.robotparser.RobotFileParser()
            rp.parse(text.splitlines())
            signals = re.findall(r"(?im)^\s*content-signal\s*:\s*(.+)$", text)
            self._robots[base] = (rp, signals)
        rp, signals = self._robots[base]
        if rp is None:
            return False, signals
        for tok in UA_TOKENS:
            if not rp.can_fetch(tok, url):
                return False, f"robots.txt disallows {tok} for {url}"
        for sig in signals:
            if re.search(r"ai-train\s*=\s*no", sig, re.I):
                return False, f"Content-Signal '{sig.strip()}' reserves AI-training use; dataset building not permitted"
        return True, "allowed"

    def _cache_paths(self, url: str):
        h = hashlib.sha256(url.encode()).hexdigest()
        return self.cache_dir / f"{h}.body", self.cache_dir / f"{h}.meta.json"

    def _get_with_retry(self, url: str, use_cache=True, check_policy=True) -> tuple[int, dict, bytes]:
        if check_policy:
            ok, why = self.policy(url)
            if not ok:
                raise PolicyRefused(why)
        body_p, meta_p = self._cache_paths(url)
        headers = {}
        if use_cache and meta_p.exists() and body_p.exists():
            meta = json.loads(meta_p.read_text())
            if meta.get("etag"):
                headers["If-None-Match"] = meta["etag"]
            if meta.get("last_modified"):
                headers["If-Modified-Since"] = meta["last_modified"]
        host = urllib.parse.urlsplit(url).netloc
        last_err = None
        for attempt in range(self.retries + 1):
            self._wait(host)
            try:
                status, hdrs, body = self._raw_get(url, headers)
            except (urllib.error.URLError, TimeoutError, ConnectionError, OSError) as e:
                last_err = e
                self.sleep(self.backoff ** attempt)
                continue
            if status == 304 and body_p.exists():
                return 200, json.loads(meta_p.read_text()).get("headers", {}), body_p.read_bytes()
            if status in (429, 500, 502, 503, 504):
                ra = hdrs.get("Retry-After")
                delay = float(ra) if ra and str(ra).isdigit() else self.backoff ** attempt
                last_err = RuntimeError(f"HTTP {status}")
                self.sleep(delay)
                continue
            if status in (401, 403):
                raise PolicyRefused(f"HTTP {status} for {url}: access restricted, not bypassing")
            if status == 200 and use_cache:
                body_p.write_bytes(body)
                lower = {k.lower(): v for k, v in hdrs.items()}
                meta_p.write_text(json.dumps({"url": url, "etag": lower.get("etag"),
                                              "last_modified": lower.get("last-modified"), "headers": {},
                                              "fetched_at": now_iso()}))
            return status, hdrs, body
        raise ConnectionError(f"giving up on {url} after {self.retries + 1} attempts: {last_err}")

    def get(self, url: str) -> bytes:
        status, _, body = self._get_with_retry(url)
        if status != 200:
            raise ConnectionError(f"HTTP {status} for {url}")
        return body


def author_from_path(parts: list[str]) -> tuple[str | None, str | None]:
    """Heuristic author extraction from file/folder names ('... @name', '...-by name 2020')."""
    for part in reversed(parts):
        stem = re.sub(r"\.(txt|json|bp|b64|blueprint)$", "", part)
        m = re.search(r"@\s*([^\s/@()（）\[\]【】,，]+)", stem)
        if m:
            return m.group(1), "filename-heuristic"
        m = re.search(r"(?:^|[\s\-_(（])by\s*[:：]?\s*([^\s/()（）\[\]【】,，\-_]+)", stem, re.I)
        if m:
            name = re.sub(r"\d{6,8}$", "", m.group(1))
            return (name or m.group(1)), "filename-heuristic"
    return None, None
