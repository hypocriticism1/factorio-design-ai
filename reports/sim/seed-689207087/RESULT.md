# PoC ①: random map -> auto-placed electronic-circuit factory (Factorio 2.1.25, base game)

- Map: seed 689207087, default map generation, peaceful. Scan radius 224 tiles.
- Plan (src/factorio_design/sim/planner.py): iron column (6 drills, 5 electric furnaces), copper column
  (10 drills, 8 electric furnaces), SimpleCircuitGenerator block (5 AM2), A*-routed belts (iron 14, copper 36
  tiles), solar field 141 panels / 119 accumulators / 9 substations, 59 poles. 572 entities, 182 wires.
- Build in game (ghost -> revive): 572/572 built, 0 failed, 182/182 wires connected.
- Simulation: 36,000 ticks (10 game minutes, covers a night), benchmark mode, ~3.4 s wall time.

| minute | circuits | iron plate | copper plate | copper cable |
|---:|---:|---:|---:|---:|
| 1 | 38 | 147 | 222 | 134 |
| 2-10 (each) | 160 | 179-181 | 239-300 | 480 |

- Measured steady state: **160 electronic circuits/min** vs theoretical 180/min (89 %).
- Bottleneck: cable direct insertion. Each circuit assembler needs 4.5 cables/s through 2 fast inserters
  (no inserter-capacity research): measured 2.0 cables/s per inserter. The analyzer's theoretical rate does
  not model inserters; this run shows the gap between theoretical and measured output.
- Power: no machine ever reported low/no power across day and night (accumulators charged and discharged).
- Iron furnaces show full_output (surplus iron because circuits run at 89 %); copper drills back up for the same reason.
- Simplifications: script-built entities (no research, crafting or resource cost), peaceful map, trees/rocks in
  footprints removed.
