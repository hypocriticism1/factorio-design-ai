"""Factorio map-version handling and 1.x -> 2.x format differences.

The `version` field is a 64-bit integer: major<<48 | minor<<32 | patch<<16 | build.

Known structural differences between 1.x and 2.x blueprint JSON that we handle:
  * direction: 1.x uses 8 directions (0..7, cardinal = 0,2,4,6); 2.x uses 16 (0..15,
    cardinal = 0,4,8,12). 1.x value d corresponds to 2.x value 2*d.
  * circuit wires: 1.x stores `connections`/`neighbours` on entities; 2.x stores a
    top-level `wires` array of [entity_a, connector_a, entity_b, connector_b].
  * entity renames (see LEGACY_ENTITY_RENAMES).
  * rails: 1.x `straight-rail`/`curved-rail` became `legacy-straight-rail`/`legacy-curved-rail`;
    the 2.x rail set (straight/half-diagonal/curved-a/curved-b) has different geometry.
  * schedules: 2.x moves train schedules into `schedules[].schedule.records` with interrupts.
  * quality: 2.x adds `quality` on entities/items (Quality mod, part of Space Age).

We NEVER claim a 1.x blueprint is 2.x compatible by rewriting its version number. The game
itself migrates 1.x strings on import; we only use the rename map to statically check names.
"""
from __future__ import annotations

from dataclasses import dataclass


@dataclass(frozen=True, order=True)
class GameVersion:
    major: int
    minor: int
    patch: int
    build: int

    @classmethod
    def from_int(cls, v: int | None) -> "GameVersion | None":
        if not isinstance(v, int) or v <= 0:
            return None
        return cls((v >> 48) & 0xFFFF, (v >> 32) & 0xFFFF, (v >> 16) & 0xFFFF, v & 0xFFFF)

    def to_int(self) -> int:
        return (self.major << 48) | (self.minor << 32) | (self.patch << 16) | self.build

    def __str__(self) -> str:
        return f"{self.major}.{self.minor}.{self.patch}"

    @property
    def family(self) -> str:
        if self.major >= 2:
            return "2.x"
        if self.major == 1:
            return "1.x"
        return f"0.{self.minor}"


# Version stamped on books we generate (matches the game-data reference).
EXPORT_VERSION = GameVersion(2, 0, 77, 0)

LEGACY_ENTITY_RENAMES = {
    "logistic-chest-active-provider": "active-provider-chest",
    "logistic-chest-passive-provider": "passive-provider-chest",
    "logistic-chest-storage": "storage-chest",
    "logistic-chest-buffer": "buffer-chest",
    "logistic-chest-requester": "requester-chest",
    "stack-inserter": "bulk-inserter",
    "stack-filter-inserter": "bulk-inserter",
    "filter-inserter": "fast-inserter",
    "straight-rail": "legacy-straight-rail",
    "curved-rail": "legacy-curved-rail",
}
LEGACY_ITEM_RENAMES = {
    "effectivity-module": "efficiency-module",
    "effectivity-module-2": "efficiency-module-2",
    "effectivity-module-3": "efficiency-module-3",
    "empty-barrel": "barrel",
    "used-up-uranium-fuel-cell": "depleted-uranium-fuel-cell",   # confirmed by in-game import (2.1.25)
    **LEGACY_ENTITY_RENAMES,
}
LEGACY_RECIPE_RENAMES = dict(LEGACY_ITEM_RENAMES)  # recipe names follow item names
# Recipes that existed in 1.1 but are gone in 2.x. Verified in Factorio 2.1.25: a 1.1 string whose
# machine uses one of these is REJECTED by import_stack (-1); the game does not clear the recipe.
LEGACY_REMOVED_RECIPES = {"rocket-control-unit", "filter-inserter", "stack-filter-inserter",
                          "artillery-targeting-remote", "discharge-defense-remote", "red-wire", "green-wire",
                          "copper-wire", "satellite"}
# Base-game 2.0 recipes absent from the Space-Age-enabled reference dump.
VANILLA_ONLY_RECIPES: set[str] = set()
# Tiles that exist in the game but are not buildable (map-editor / sandbox blueprints).
NON_BUILDABLE_TILES = {"water", "deepwater", "water-green", "deepwater-green", "water-shallow", "water-mud",
                       "out-of-map", "lab-dark-1", "lab-dark-2", "lab-white", "tutorial-grid"}


def version_of(obj: dict) -> GameVersion | None:
    for k in ("blueprint", "blueprint_book", "upgrade_planner", "deconstruction_planner"):
        if k in obj and isinstance(obj[k], dict):
            return GameVersion.from_int(obj[k].get("version"))
    return GameVersion.from_int(obj.get("version"))


def direction_count(version: GameVersion | None) -> int:
    return 16 if version is not None and version.major >= 2 else 8


def to_16dir(direction: int, version: GameVersion | None) -> int:
    """Return direction in 2.x 16-way units."""
    d = int(direction or 0)
    return d if direction_count(version) == 16 else (d * 2) % 16


def migrate_entity_name(name: str, version: GameVersion | None) -> str:
    if version is not None and version.major < 2:
        return LEGACY_ENTITY_RENAMES.get(name, name)
    return name


def migrate_item_name(name: str, version: GameVersion | None) -> str:
    if version is not None and version.major < 2:
        return LEGACY_ITEM_RENAMES.get(name, name)
    return name


def migrate_recipe_name(name: str, version: GameVersion | None) -> str:
    if version is not None and version.major < 2:
        return LEGACY_RECIPE_RENAMES.get(name, name)
    return name


def recipe_known_elsewhere(name: str, version: GameVersion | None) -> str | None:
    """Reason a recipe missing from the reference data is still acceptable, else None."""
    if name.startswith("parameter-"):
        return "blueprint parameter placeholder (2.0 parametrised blueprint)"
    if name in VANILLA_ONLY_RECIPES:
        return "base-game recipe not present in the Space-Age-enabled reference dump"
    return None


def legacy_removed_recipe(name: str, version: GameVersion | None) -> bool:
    return version is not None and version.major < 2 and name in LEGACY_REMOVED_RECIPES
