from factorio_design.parsers.fatul_format import convert, is_fatul


def test_fatul_roundtrip():
    fat = {"index": 3, "blueprint": {"item": "blueprint", "shift_x": 2, "shift_y": -1, "version": 1, "entities": [
        {"name": "small-electric-pole", "position": {"x": 0.5, "y": 0.5}, "neighbours": ["3,0"]},
        {"name": "small-electric-pole", "position": {"x": 3.5, "y": 0.5}, "neighbours": ["-3,0"],
         "connections": {"1": {"red": [{"entity_rel": "-3,0"}]}}},
        {"name": "locomotive", "position": {"x": 10, "y": 0.5}}],
        "schedules": [{"locomotives": ["9.5,0"], "schedule": []}]}}
    assert is_fatul(fat)
    g = convert(fat)
    bp = g["blueprint"]
    assert "index" not in g and "shift_x" not in bp
    assert [e["entity_number"] for e in bp["entities"]] == [1, 2, 3]
    assert bp["entities"][0]["neighbours"] == [2] and bp["entities"][1]["neighbours"] == [1]
    assert bp["entities"][1]["connections"]["1"]["red"] == [{"entity_id": 1}]
    assert bp["entities"][0]["position"] == {"x": 2.5, "y": -0.5}     # shift applied
    assert bp["schedules"][0]["locomotives"] == [3]
    assert not is_fatul(g)
