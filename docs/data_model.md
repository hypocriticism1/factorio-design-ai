# Data model (SQLite) and Phase 2 interfaces

`blueprints` - one row per normalized-unique blueprint (`id = "bp-" + sha256(canonical JSON)[:20]`).
Key columns: `game_version, version_family (1.x/2.x), edition (vanilla|space-age|legacy|modded), dlc_required,
mods_required, unknown_names, products, recipes, machines, belts, inserters, modules, beacons, qualities,
technologies, entities, width, height, bbox_area, occupied_area, build_items, theoretical_output,
theoretical_input, throughput_kind ('theoretical'), measured_output (NULL until simulated), estimated_power_kw,
primary_category, categories, category_reasons, status, failed_stage, h_norm, h_shift, h_pose, features,
duplicate_of, redistributable, licenses, generated, string, normalized (zlib JSON)`.

`occurrences` - every place a blueprint was seen (source, URL at pinned commit, book path, index path, label,
author, license). Never deleted by dedup.
`validations` - one row per (blueprint, stage): DECODED, SCHEMA_VALID, STATIC_VALID, GAME_IMPORT_VERIFIED,
SIMULATION_VERIFIED with PASS/FAIL/NOT_RUN/SKIPPED and JSON detail.
`dedup` - level 2-5 relations (`duplicate` for L3, `similar_candidate` for L4/L5) with scores.
`raw_strings`, `books` (original book trees with refs to blueprint ids), `sources`, `bp_fts` (FTS5 trigram).

Phase 2 entry points (`factorio_design.adapters.base`): `DesignRequest`, `DesignResult`, `DesignEngine`
(implemented by `SimpleCircuitGenerator`; `SpaghettioEngine` adapter), `DesignMetrics.per_area/per_build_cost`,
`compare_same_product(rows, item)`.

```python
from factorio_design.storage.db import connect, search
from factorio_design.adapters.base import compare_same_product
con = connect("data/catalog/catalog.sqlite")
print(compare_same_product(search(con, item="electronic-circuit", limit=500), "electronic-circuit")[:5])
```
