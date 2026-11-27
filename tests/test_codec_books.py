import base64
import json
import zlib

import pytest

from conftest import BALANCER, V11, V20, bp, ent
from factorio_design.parsers.books import build_tree, count_books, iter_leaves
from factorio_design.parsers.codec import DecodeError, Limits, decode, encode, looks_like_blueprint_string
from factorio_design.parsers.versions import GameVersion, migrate_entity_name, to_16dir


def test_roundtrip():
    obj = bp(BALANCER)
    s = encode(obj)
    assert s.startswith("0eN") and looks_like_blueprint_string(s)
    assert decode(s) == obj
    assert decode("  " + s[:10] + "\n" + s[10:] + "\n") == obj  # whitespace tolerated


def test_default_zlib_level_header_accepted():
    obj = bp(BALANCER)
    s = "0" + base64.b64encode(zlib.compress(json.dumps(obj).encode(), 6)).decode()
    assert s.startswith("0eJ") and decode(s) == obj


@pytest.mark.parametrize("bad,stage", [
    ("", "format"), ("1eNqrVg==", "format"), ("0eN!!!", "base64"),
    ("0" + base64.b64encode(b"not zlib").decode(), "zlib"),
    ("0" + base64.b64encode(zlib.compress(b"{not json")).decode(), "json"),
    ("0" + base64.b64encode(zlib.compress(b'{"foo": 1}')).decode(), "schema"),
    ("0" + base64.b64encode(zlib.compress(b'[1,2]')).decode(), "schema"),
])
def test_bad_data(bad, stage):
    with pytest.raises(DecodeError) as e:
        decode(bad)
    assert e.value.stage == stage


def test_truncated_stream():
    s = encode(bp(BALANCER))
    raw = base64.b64decode(s[1:])[:-6]
    with pytest.raises(DecodeError) as e:
        decode("0" + base64.b64encode(raw).decode())
    assert e.value.stage == "zlib"


def test_decompression_bomb_limit():
    payload = json.dumps({"blueprint": {"label": "x" * 5_000_000}}).encode()
    s = "0" + base64.b64encode(zlib.compress(payload, 9)).decode()
    assert len(s) < 20_000  # tiny string ...
    with pytest.raises(DecodeError) as e:
        decode(s, Limits(max_decompressed_bytes=1_000_000))  # ... expanding to 5 MB
    assert e.value.stage == "limit"
    assert decode(s, Limits(max_decompressed_bytes=10_000_000))["blueprint"]["label"].startswith("x")


def test_encoded_size_limit():
    s = encode(bp(BALANCER))
    with pytest.raises(DecodeError) as e:
        decode(s, Limits(max_string_bytes=10))
    assert e.value.stage == "limit"


def nested():
    inner = {"blueprint_book": {"label": "inner", "version": V20, "blueprints": [
        dict(bp(BALANCER, label="deep"), index=0)]}}
    mid = {"blueprint_book": {"label": "mid", "version": V20, "blueprints": [
        dict(inner, index=0), dict(bp([ent("inserter", 0.5, 0.5)], label="b"), index=3),
        {"index": 4, "upgrade_planner": {"settings": {}, "version": V20}}]}}
    return {"blueprint_book": {"label": "top", "version": V20, "active_index": 0, "blueprints": [
        dict(mid, index=0), dict(bp([ent("lab", 1.5, 1.5)], label="c"), index=1)]}}


def test_nested_books():
    obj = nested()
    leaves = list(iter_leaves(decode(encode(obj))))
    assert [l.kind for l in leaves] == ["blueprint", "blueprint", "upgrade_planner", "blueprint"]
    assert leaves[0].path == ["top", "mid", "inner"] and leaves[0].index_path == [0, 0, 0]
    assert leaves[1].index_path == [0, 3]
    assert count_books(obj) == 3
    tree = build_tree(obj, lambda lf: lf.body.get("label"))
    assert tree["children"][0]["children"][0]["children"][0]["ref"] == "deep"
    assert tree["children"][0]["children"][1]["index"] == 3


def test_book_depth_limit():
    obj = bp(BALANCER)
    for _ in range(80):
        obj = {"blueprint_book": {"blueprints": [dict(obj, index=0)]}}
    with pytest.raises(DecodeError):
        list(iter_leaves(obj))


def test_versions():
    v = GameVersion(1, 1, 87, 0)
    assert GameVersion.from_int(v.to_int()) == v and v.family == "1.x"
    assert GameVersion.from_int(V20).family == "2.x"
    assert GameVersion.from_int(None) is None
    assert to_16dir(2, GameVersion.from_int(V11)) == 4   # 1.x east -> 2.x east
    assert to_16dir(4, GameVersion.from_int(V20)) == 4
    assert migrate_entity_name("stack-inserter", GameVersion.from_int(V11)) == "bulk-inserter"
    assert migrate_entity_name("stack-inserter", GameVersion.from_int(V20)) == "stack-inserter"
    assert migrate_entity_name("logistic-chest-requester", GameVersion.from_int(V11)) == "requester-chest"
