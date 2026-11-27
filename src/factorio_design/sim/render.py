"""PNG rendering of a plan over the scanned terrain (needs Pillow; skipped if unavailable)."""
from __future__ import annotations

ORE = {"iron-ore": (110, 140, 170), "copper-ore": (200, 110, 60), "coal": (25, 25, 25), "stone": (170, 150, 110),
       "uranium-ore": (90, 200, 60), "crude-oil": (120, 60, 140)}
ENT = {"transport-belt": (230, 200, 40), "electric-mining-drill": (80, 160, 220), "electric-furnace": (220, 90, 60),
       "assembling-machine-2": (120, 200, 120), "fast-inserter": (90, 140, 255), "solar-panel": (60, 70, 90),
       "accumulator": (150, 150, 160), "substation": (255, 255, 255), "medium-electric-pole": (255, 140, 200),
       "iron-chest": (180, 120, 60)}


def render(plan, path, scale: int = 7, margin: int = 25) -> bool:
    try:
        from PIL import Image, ImageDraw
    except ImportError:
        return False
    xs = [e["x"] for e in plan.ents]
    ys = [e["y"] for e in plan.ents]
    x0, x1, y0, y1 = int(min(xs)) - margin, int(max(xs)) + margin, int(min(ys)) - margin, int(max(ys)) + margin
    img = Image.new("RGB", ((x1 - x0) * scale, (y1 - y0) * scale), (40, 38, 32))
    d = ImageDraw.Draw(img)

    def cell(x, y, c):
        d.rectangle([(x - x0) * scale, (y - y0) * scale, (x - x0 + 1) * scale - 1, (y - y0 + 1) * scale - 1], fill=c)
    for name, tiles in plan.scan.ore.items():
        c = tuple(v // 2 + 20 for v in ORE.get(name, (90, 90, 90)))
        for (x, y) in tiles:
            if x0 <= x < x1 and y0 <= y < y1:
                cell(x, y, c)
    for (x, y) in plan.scan.blocked:
        if x0 <= x < x1 and y0 <= y < y1:
            cell(x, y, (30, 60, 110))
    for e in plan.ents:
        a = (e["x"] - e["w"] / 2 - x0) * scale
        b = (e["y"] - e["h"] / 2 - y0) * scale
        d.rectangle([a + 1, b + 1, a + e["w"] * scale - 2, b + e["h"] * scale - 2], fill=ENT.get(e["name"], (200, 0, 200)))
    img.save(path)
    return True
