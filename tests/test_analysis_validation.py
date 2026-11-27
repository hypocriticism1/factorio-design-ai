from conftest import BALANCER, V11, V20, bp, ent
from factorio_design.adapters.simple_generator import SimpleCircuitGenerator
from factorio_design.analyzers.analyze import analyze
from factorio_design.classifiers.classify import classify
from factorio_design.parsers.normalize import (canonical, h_norm, h_pose, h_shift, legacy_wires, origin_shift,
                                               pattern_features, cosine)
from factorio_design.parsers.versions import GameVersion
from factorio_design.validators.static import schema_check, static_check

G20 = GameVersion.from_int(V20)
G11 = GameVersion.from_int(V11)


def body(entities, version=V20, **kw):
    return bp(entities, version, **kw)["blueprint"]


def shifted(entities, dx, dy):
    return [dict(e, position={"x": e["position"]["x"] + dx, "y": e["position"]["y"] + dy}) for e in entities]


def test_generated_circuit_block_analysis():
    b = SimpleCircuitGenerator().build(1)["blueprint"]
    a = analyze(b, G20)
    assert a.theoretical_output_per_min == {"electronic-circuit": 180.0}
    assert a.theoretical_input_per_min == {"copper-plate": 270.0, "iron-plate": 180.0}
    assert (a.width, a.height) == (9, 11)
    assert a.machines == {"assembling-machine-2": 5}
    assert a.estimated_power_kw == 750.0
    assert a.dlc_required == [] and a.mods_required == []
    assert "theoretical" in " ".join(a.throughput_notes)
    st = static_check(b, G20, a)
    assert st["ok"], st
    primary, cats, _ = classify(a, b["label"])
    assert primary == "circuits"


def test_modules_and_beacons():
    m = ent("assembling-machine-3", 1.5, 1.5, recipe="iron-gear-wheel",
            items=[{"id": {"name": "speed-module-3"}, "items": {"in_inventory": [{"inventory": 4, "stack": i} for i in range(4)]}}])
    beacon = ent("beacon", 5.5, 1.5, items=[{"id": {"name": "speed-module-3"},
                                              "items": {"in_inventory": [{"inventory": 1, "stack": 0}, {"inventory": 1, "stack": 1}]}}])
    a0 = analyze(body([m]), G20)
    a1 = analyze(body([m, beacon]), G20)
    assert a1.theoretical_output_per_min["iron-gear-wheel"] > a0.theoretical_output_per_min["iron-gear-wheel"]
    assert a1.modules == {"speed-module-3": 6} and a1.beacons == {"beacon": 1}


def test_quality_and_dlc_detection():
    a = analyze(body([ent("foundry", 2.5, 2.5, recipe="molten-iron")]), G20)
    assert "space-age" in a.dlc_required
    a = analyze(body([ent("assembling-machine-2", 1.5, 1.5, quality="rare")]), G20)
    assert "quality" in a.dlc_required and "rare" in a.qualities
    cc = ent("constant-combinator", 0.5, 0.5, control_behavior={"sections": {"sections": [{"index": 1, "filters": [
        {"index": 1, "name": "iron-plate", "count": 1, "quality": "epic", "comparator": "="}]}]}})
    assert "quality" in analyze(body([cc]), G20).dlc_required


def test_mod_detection_and_static_failure():
    b = body([ent("logistic-train-stop", 1, 1), ent("transport-belt", 5.5, 5.5)])
    a = analyze(b, G20)
    assert a.mods_required == ["LogisticTrainNetwork"]
    st = static_check(b, G20, a)
    assert not st["ok"] and "unknown prototypes" in st["errors"][0]


def test_collision_and_recipe_checks():
    b = body([ent("assembling-machine-2", 1.5, 1.5), ent("assembling-machine-2", 2.5, 1.5)])
    st = static_check(b, G20, analyze(b, G20))
    assert not st["ok"] and st["collisions"] == 1
    b = body([ent("stone-furnace", 1, 1), ent("assembling-machine-1", 5.5, 5.5, recipe="sulfuric-acid")])
    st = static_check(b, G20, analyze(b, G20))
    assert any("cannot craft" in e for e in st["errors"])
    b = body([ent("transport-belt", 0.5, 0.5, direction=20)])
    assert not static_check(b, G20, analyze(b, G20))["ok"]


def test_legacy_blueprint_static():
    b = body([ent("stack-inserter", 0.5, 0.5, direction=2), ent("assembling-machine-2", 2.5, 0.5, recipe="rocket-control-unit"),
              ent("logistic-chest-requester", 4.5, 0.5)], version=V11)
    a = analyze(b, G11)
    assert a.entities["bulk-inserter"] == 1 and "requester-chest" in a.entities
    st = static_check(b, G11, a)
    assert not st["ok"] and any("removed in 2.x" in e for e in st["errors"])   # game rejects these
    b["entities"][1]["recipe"] = "iron-gear-wheel"
    st = static_check(b, G11, analyze(b, G11))
    assert st["ok"], st
    assert "rename map" in st["target"]
    b = body([ent("transport-belt", 0.5, 0.5, direction=9)], version=V11)  # 1.x has only 8 directions
    assert not static_check(b, G11, analyze(b, G11))["ok"]


def test_schema_check():
    assert schema_check(body(BALANCER)) == []
    assert schema_check({"entities": [{"name": 3, "position": {"x": "a"}}]})
    assert schema_check({"entities": [], "tiles": []}) == ["blueprint is empty (no entities and no tiles)"]
    b = body(BALANCER)
    b["wires"] = [[1, 1, 99, 1]]
    assert any("missing entity_number" in e for e in schema_check(b))


def test_dedup_hashes():
    base = body(BALANCER)
    moved = body(shifted(BALANCER, 10, -6))
    relabeled = body(BALANCER, label="other name")
    assert h_norm(base, G20) == h_norm(relabeled, G20)            # metadata ignored
    assert h_norm(base, G20) != h_norm(moved, G20)                # level 2 keeps coordinates
    assert h_shift(base, G20) == h_shift(moved, G20)              # level 3 translation-invariant
    rotated = body([dict(e, position={"x": -e["position"]["y"], "y": e["position"]["x"]},
                         direction=(e.get("direction", 0) + 4) % 16) for e in BALANCER])
    assert h_shift(base, G20) != h_shift(rotated, G20)
    assert h_pose(base, G20) == h_pose(rotated, G20)              # level 4 candidate
    # functional difference must not merge: belt direction / recipe / circuit wires
    flipped = body([dict(e, direction=0) for e in BALANCER])
    assert h_shift(base, G20) != h_shift(flipped, G20)
    r1 = body([ent("assembling-machine-2", 1.5, 1.5, recipe="iron-gear-wheel")])
    r2 = body([ent("assembling-machine-2", 1.5, 1.5, recipe="copper-cable")])
    assert h_shift(r1, G20) != h_shift(r2, G20)
    w = body([ent("small-electric-pole", 0.5, 0.5), ent("small-electric-pole", 3.5, 0.5)])
    w2 = dict(w, wires=[[1, 1, 2, 1]])
    assert h_shift(w, G20) != h_shift(w2, G20)
    # 1.x and 2.x never merge
    assert h_shift(base, G20) != h_shift(body(BALANCER, version=V11), G11)
    f1 = pattern_features(base, G20, 2, 4)["hist"]
    assert cosine(f1, f1) > 0.999


def test_entity_number_independent():
    a = body(BALANCER)
    rev = body(list(reversed(BALANCER)))
    assert h_norm(a, G20) == h_norm(rev, G20)


def test_coordinate_normalisation():
    b = body(shifted(BALANCER, 101, 33))
    dx, dy = origin_shift(b, G20)
    assert dx % 2 == 0 and dy % 2 == 0
    c = canonical(b, G20, shift=True)
    assert min(e["position"]["x"] for e in c["entities"]) >= 0
    assert min(e["position"]["y"] for e in c["entities"]) >= 0


def test_legacy_wire_conversion():
    ents = [{"entity_number": 1, "name": "small-electric-pole", "position": {"x": 0.5, "y": 0.5}, "neighbours": [2],
             "connections": {"1": {"red": [{"entity_id": 2}]}}},
            {"entity_number": 2, "name": "small-electric-pole", "position": {"x": 3.5, "y": 0.5}, "neighbours": [1],
             "connections": {"1": {"red": [{"entity_id": 1}]}}}]
    w = legacy_wires(ents)
    assert sorted(map(tuple, w)) == [(1, 1, 2, 1), (1, 5, 2, 5)]


def test_classification():
    a = analyze(body(BALANCER), G20)
    assert classify(a, "4-4 balancer")[0] == "belt-balancer"
    f = body([ent("stone-furnace", 1 + 2 * i, 1) for i in range(6)])
    p, cats, reasons = classify(analyze(f, G20), "iron smelting column")
    assert p == "smelting" and "smelting" in reasons
    # a keyword alone must not create a content category without supporting entities
    p, cats, _ = classify(analyze(body(BALANCER), G20), "train station")
    assert "train-station" not in cats
