"""Access to the trimmed Factorio 2.0 prototype reference (see scripts/build_gamedata.py)."""
from __future__ import annotations

import json
import re
from functools import lru_cache
from pathlib import Path

DATA_FILE = Path(__file__).parent / "data" / "gamedata-2.0.json"
DLC_ORIGINS = {"space-age", "quality", "elevated-rails"}

# Entities exempt from tile-occupancy collision checks: rail geometry is not a simple
# rectangle and elevated rails live on a separate layer.
RAIL_LIKE = re.compile(r"(rail|rail-ramp|rail-support)$|^(legacy-)?(straight|curved|half-diagonal)-rail|rail-signal|rail-chain-signal|^elevated-")
OFF_GRID_OK = {"land-mine"}

# Tile name -> item that places it (2.0). Unknown tiles fall back to the tile name.
TILE_ITEMS = {
    "stone-path": "stone-brick", "concrete": "concrete", "hazard-concrete-left": "hazard-concrete",
    "hazard-concrete-right": "hazard-concrete", "refined-concrete": "refined-concrete",
    "refined-hazard-concrete-left": "refined-hazard-concrete", "refined-hazard-concrete-right": "refined-hazard-concrete",
    "landfill": "landfill", "space-platform-foundation": "space-platform-foundation", "foundation": "foundation",
    "artificial-yumako-soil": "artificial-yumako-soil", "artificial-jellynut-soil": "artificial-jellynut-soil",
    "overgrowth-yumako-soil": "overgrowth-yumako-soil", "overgrowth-jellynut-soil": "overgrowth-jellynut-soil",
    "ice-platform": "ice-platform",
}
QUALITY_LEVEL = {"normal": 0, "uncommon": 1, "rare": 2, "epic": 3, "legendary": 5}

BELT_TYPES = {"transport-belt", "underground-belt", "splitter", "loader", "loader-1x1", "linked-belt", "lane-splitter"}
MACHINE_TYPES = {"assembling-machine", "furnace", "rocket-silo", "mining-drill", "lab", "agricultural-tower",
                 "asteroid-collector", "fusion-reactor", "fusion-generator", "reactor", "boiler", "generator",
                 "burner-generator", "offshore-pump"}
CRAFTING_TYPES = {"assembling-machine", "furnace", "rocket-silo"}


class GameData:
    def __init__(self, d: dict):
        self.meta = d["_meta"]
        self.entities: dict = d["entities"]
        self.items: dict = d["items"]
        self.fluids = set(d["fluids"])
        self.recipes: dict = d["recipes"]
        self.technologies: dict = d["technologies"]
        self.qualities: dict = d["qualities"]
        self.tiles = set(d["tiles"])
        self.virtual_signals = set(d.get("virtual_signals", []))
        self.recipe_unlocked_by: dict[str, list[str]] = {}
        for t, td in self.technologies.items():
            for r in td["unlocks"]:
                self.recipe_unlocked_by.setdefault(r, []).append(t)

    def size(self, name: str, direction16: int = 0) -> tuple[int, int]:
        e = self.entities.get(name)
        w, h = (e.get("size") or [1, 1]) if e else (1, 1)
        if direction16 in (4, 12):  # east / west swap footprint
            w, h = h, w
        return int(w), int(h)

    def item_for_entity(self, name: str) -> str:
        e = self.entities.get(name)
        if e and e.get("minable_result"):
            return e["minable_result"]
        return name

    def origin(self, kind: str, name: str) -> str | None:
        table = {"entity": self.entities, "item": self.items, "recipe": self.recipes}[kind]
        rec = table.get(name)
        return rec.get("origin") if rec else None


@lru_cache(maxsize=1)
def load() -> GameData:
    return GameData(json.loads(DATA_FILE.read_text(encoding="utf-8")))


def parse_power(s) -> float | None:
    """'150kW' -> 150.0 (kW)."""
    if s is None:
        return None
    if isinstance(s, (int, float)):
        return float(s) / 1000.0
    m = re.fullmatch(r"\s*([0-9.]+)\s*([kMGT]?)W\s*", str(s))
    if not m:
        return None
    mult = {"": 1e-3, "k": 1.0, "M": 1e3, "G": 1e6, "T": 1e9}[m.group(2)]
    return float(m.group(1)) * mult


# Prototype-name prefixes of common mods, used to name mod requirements (heuristic).
KNOWN_MOD_PREFIXES = [
    ("logistic-train-stop", "LogisticTrainNetwork"), ("ltn-", "LogisticTrainNetwork"),
    ("se-", "space-exploration"), ("angels-", "Angel's mods"), ("bob", "Bob's mods"), ("basic-transport-belt", "Bob's mods"),
    ("basic-underground-belt", "Bob's mods"), ("basic-splitter", "Bob's mods"), ("dect-", "Dectorio"),
    ("kr-", "Krastorio2"), ("miniloader", "miniloader"), ("aai-", "AAI mods"), ("77-", "unknown armor/equipment mod"),
    ("py", "Pyanodons (guess)"), ("ee-", "EditorExtensions"), ("cybersyn", "Project Cybersyn"),
    ("recipe:se-", "space-exploration"), ("recipe:angels-", "Angel's mods"), ("recipe:bob", "Bob's mods"),
    ("recipe:kr-", "Krastorio2"), ("tile:dect-", "Dectorio"),
]


def guess_mods(unknown_names: list[str]) -> list[str]:
    mods = set()
    for n in unknown_names:
        n2 = n.split(":", 1)[1] if n.startswith("signal:") else n
        for pref, mod in KNOWN_MOD_PREFIXES:
            if n.startswith(pref) or n2.startswith(pref):
                mods.add(mod)
                break
        else:
            mods.add("UNKNOWN_MOD")
    return sorted(mods)
