"""Recursive blueprint-book traversal that keeps the original book structure."""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Callable, Iterator

from .codec import BLUEPRINT_KINDS, DecodeError

MAX_BOOK_DEPTH = 64


@dataclass
class Leaf:
    kind: str                 # "blueprint" | "upgrade_planner" | "deconstruction_planner"
    body: dict                # the inner object, e.g. obj["blueprint"]
    path: list[str] = field(default_factory=list)   # labels of enclosing books
    index_path: list[int] = field(default_factory=list)
    inherited_version: int | None = None

    @property
    def wrapped(self) -> dict:
        return {self.kind: self.body}


def _kind(obj: dict) -> str | None:
    for k in BLUEPRINT_KINDS:
        if k in obj and isinstance(obj[k], dict):
            return k
    return None


def iter_leaves(obj: dict, _path=None, _ipath=None, _depth=0, _version=None) -> Iterator[Leaf]:
    """Yield every non-book object inside `obj` (depth-first, in book order)."""
    if _depth > MAX_BOOK_DEPTH:
        raise DecodeError("schema", f"book nesting deeper than {MAX_BOOK_DEPTH}")
    path = _path or []
    ipath = _ipath or []
    kind = _kind(obj)
    if kind is None:
        raise DecodeError("schema", f"object at {'/'.join(path) or '<root>'} has no known kind")
    body = obj[kind]
    version = body.get("version", _version)
    if kind == "blueprint_book":
        children = body.get("blueprints", [])
        if not isinstance(children, list):
            raise DecodeError("schema", "blueprint_book.blueprints is not a list")
        label = body.get("label") or "(unnamed book)"
        for pos, child in enumerate(children):
            if not isinstance(child, dict):
                raise DecodeError("schema", "book child is not an object")
            idx = child.get("index", pos)
            yield from iter_leaves(child, path + [label], ipath + [idx], _depth + 1, version)
    else:
        yield Leaf(kind, body, path, ipath, version)


def build_tree(obj: dict, ref: Callable[[Leaf], str | None], _depth=0, _path=None, _ipath=None, _version=None) -> dict:
    """Return a structure-only tree: books keep metadata, leaves are replaced by refs."""
    path = _path or []
    ipath = _ipath or []
    kind = _kind(obj)
    body = obj[kind]
    version = body.get("version", _version)
    if kind == "blueprint_book":
        label = body.get("label") or "(unnamed book)"
        node = {k: body[k] for k in ("label", "description", "icons", "version", "active_index") if k in body}
        node["kind"] = "blueprint_book"
        node["children"] = []
        for pos, child in enumerate(body.get("blueprints", [])):
            idx = child.get("index", pos)
            c = build_tree(child, ref, _depth + 1, path + [label], ipath + [idx], version)
            c["index"] = idx
            node["children"].append(c)
        return node
    leaf = Leaf(kind, body, path, ipath, version)
    return {"kind": kind, "label": body.get("label"), "ref": ref(leaf)}


def count_books(obj: dict) -> int:
    kind = _kind(obj)
    if kind != "blueprint_book":
        return 0
    return 1 + sum(count_books(c) for c in obj[kind].get("blueprints", []) if isinstance(c, dict))
