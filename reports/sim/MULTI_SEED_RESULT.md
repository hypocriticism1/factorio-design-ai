# PoC ①: auto-placed electronic-circuit factory on 5 random maps (Factorio 2.1.25, base game)

Pipeline: `run_scan_all.bat` (map per seed + terrain scan) -> `scripts/make_sim_package.py plan` (planner)
-> `run_build_all.bat` (ghost -> revive build, 36,000-tick simulation, stats every minute).

| seed | entities built | failed | wires | circuits/min, minutes 1..10 | steady (3-10) | low/no power |
|---|---:|---:|---:|---|---:|---:|
| 689207087 | 576 | 0 | 182/182 | 42, 180 ×9 | 180 | 0 |
| 3795623266 | 591 | 0 | 194/194 | 18, 180 ×9 | 180 | 0 |
| 1098695097 | 702 | 0 | 191/191 | 0, 149, 180 ×8 | 180 | 0 |
| 3170900733 | 593 | 0 | 177/177 | 58, 180 ×9 | 180 | 0 |
| 1161389842 | 649 | 0 | 180/180 | 18, 180 ×9 | 180 | 0 |

- Circuit block v0.2 (3 cable inserters per circuit machine) reaches the theoretical 180/min on every map.
  v0.1 (2 inserters) measured 160/min on seed 689207087 (inserter-limited), see seed-689207087/RESULT.md.
- Ramp-up depends on belt length: seed 1098695097 (79 + 82 belt tiles) produced its first circuits in minute 2.
- Planner fix found on these maps: on seed 3795623266 the first-chosen iron layout blocked every copper site;
  the planner now retries with swapped order and alternative ranked sites.
- Each map covers a full night; accumulators carried the load (no low/no-power status in any sample).
- Simplifications: script-built entities (no research/crafting/resource cost), peaceful maps,
  trees/rocks removed in footprints, enemy bases within 400 tiles removed.
