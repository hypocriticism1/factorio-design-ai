# ② Interface extraction + in-game bench (Factorio 2.1.25, base game)

Extraction (src/factorio_design/analyzers/interfaces.py), whole catalogue of 5,476 blueprints:
- production designs (recipes, no trains, no bot requesters): 699; 666 (95 %) have both inputs and outputs
  (belt, chest or pipe ports). Reference check: the generated circuit block's 3 ports match exactly.

Bench (src/factorio_design/sim/fda-bench, scripts/make_bench_package.py, scripts/analyze_bench.py):
each blueprint on its own lab surface, extracted input ports kept full, output ports emptied every tick,
all research unlocked, infinite power wired to one of its poles, burners topped up with coal,
2 min warm-up + 3 min measure. Ratio = items leaving output ports / theoretical net output.

| run | change | designs | >= 0.8 |
|---|---|---:|---:|
| 1 | no research (bug) | 49 measured | only always-unlocked recipes worked |
| 2 | research unlocked, 1 item -> both lanes, 2 items -> 1 per lane | 104 | 39 |
| 3 | lanes used by producers kept free, drains at dead ends, mixed items | 101 | 42 |
| best of 2+3 | | 107 | **53** (41 at >= 0.95) |

- The generated circuit block: run 2 = 0 (iron flooded the output lane), run 3 = 1.00 after lane inference
  (it also measured 180/min on 5 random maps).
- Remaining failures (27 near zero): mostly ingredient shortage. Likely causes: items assigned to the wrong
  port when chains merge, lane-specific designs (one item per lane), inputs entering through structures the
  extractor does not model yet; 2 designs fail during setup (entity invalidated while building).
- Reference-data limit: Space-Age-enabled recipes make 3 module/artillery designs ask for DLC items; those
  candidates are now excluded.
