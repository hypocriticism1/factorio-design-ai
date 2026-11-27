"""Blueprint exchange-string codec.

Format (Factorio 0.15+ through 2.x): one version byte ('0'), then base64 of zlib-deflated JSON.
Decoding enforces size limits so a malicious or corrupt string cannot exhaust memory
(zip bomb protection).
"""
from __future__ import annotations

import base64
import binascii
import json
import zlib
from dataclasses import dataclass

DEFAULT_MAX_STRING_BYTES = 64 * 1024 * 1024        # encoded string length
DEFAULT_MAX_DECOMPRESSED_BYTES = 512 * 1024 * 1024  # inflated JSON size

BLUEPRINT_KINDS = ("blueprint", "blueprint_book", "upgrade_planner", "deconstruction_planner")


class DecodeError(ValueError):
    """Raised when a string cannot be decoded as a blueprint exchange string."""

    def __init__(self, stage: str, message: str):
        super().__init__(f"[{stage}] {message}")
        self.stage = stage


@dataclass(frozen=True)
class Limits:
    max_string_bytes: int = DEFAULT_MAX_STRING_BYTES
    max_decompressed_bytes: int = DEFAULT_MAX_DECOMPRESSED_BYTES


def clean_string(s: str) -> str:
    return "".join(s.split())


def decode(s: str, limits: Limits = Limits()) -> dict:
    """Decode an exchange string into its JSON object."""
    s = clean_string(s)
    if not s:
        raise DecodeError("format", "empty string")
    if len(s) > limits.max_string_bytes:
        raise DecodeError("limit", f"encoded string is {len(s)} bytes > limit {limits.max_string_bytes}")
    if s[0] != "0":
        raise DecodeError("format", f"unsupported version byte {s[0]!r} (expected '0')")
    try:
        compressed = base64.b64decode(s[1:], validate=True)
    except (binascii.Error, ValueError) as e:
        raise DecodeError("base64", str(e)) from None
    d = zlib.decompressobj()
    try:
        raw = d.decompress(compressed, limits.max_decompressed_bytes)
    except zlib.error as e:
        raise DecodeError("zlib", str(e)) from None
    if d.unconsumed_tail:
        raise DecodeError("limit", f"decompressed data exceeds limit {limits.max_decompressed_bytes} bytes")
    if not d.eof:
        raise DecodeError("zlib", "truncated deflate stream")
    try:
        obj = json.loads(raw)
    except (UnicodeDecodeError, json.JSONDecodeError) as e:
        raise DecodeError("json", str(e)) from None
    if not isinstance(obj, dict) or not any(k in obj for k in BLUEPRINT_KINDS):
        raise DecodeError("schema", f"top-level object has none of {BLUEPRINT_KINDS}")
    return obj


def encode(obj: dict, level: int = 9) -> str:
    """Encode a JSON object into an exchange string."""
    raw = json.dumps(obj, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    return "0" + base64.b64encode(zlib.compress(raw, level)).decode("ascii")


def looks_like_blueprint_string(s: str) -> bool:
    s = s.strip()
    return len(s) > 20 and s[0] == "0" and s[1] == "e" and s[2] in "AFJN"
