# Factorio Design AI (mod)

Stand near iron, copper and coal ore, open the window (shortcut bar button or **Ctrl+Shift+F**), pick a product and press **Plan**.
The mod scans the area around you, plans a complete factory for it and shows a preview.
Press **Place** to put it down as ghosts for your construction robots (or for you to build by hand).

Products, measured in Factorio 2.1.25 (10-minute runs on fresh random maps, rate over the last 5 minutes):

| Product | Early game | Mid game | Late game |
|---|---:|---:|---:|
| Electronic circuit | 90/min (measured 102.8 to 103.2 on 3 maps) | 180/min (180.0) | 180/min (180.0 on 5 maps) |
| Automation science pack | 60/min (60.0 on 4 maps) | 90/min (90.0) | 90/min (90.0 on 3 maps) |
| Logistic science pack | 30/min (30.0 on 4 maps) | 45/min (45.2) | 45/min (45.0 to 45.4 on 3 maps) |
| Military science pack | - | 18/min (17.6 to 18.4 on 5 maps) | 18/min (17.6 on 2 maps) |
| Chemical science pack | - | 15/min (14.4 to 15.6 on 4 maps, 20-minute runs) | 15/min (14.4 with solar) |
| Production science pack | - | 10/min (9.6 to 11.4 on 3 maps, 20-minute runs) | 10/min (9.6 with solar) |
| Utility science pack | - | 5/min (4.2 to 6.0 on 3 maps, 40-minute runs; main bus) | 5/min (6.6 with solar) |
| Plastic bar (+ sulfur) | - | 45/min plastic | 45/min plastic |

Military science is built from several blocks joined by belts: firearm magazines, piercing rounds (steel and
copper on one belt, a lane each), grenades, walls and steel furnaces feed the final assemblers. Every block
takes its inputs on belts of its own and puts its product on a separate belt, so items never mix.

Chemical science adds oil. The oil block (two refineries on basic oil processing, a plastic plant and a sulfur
plant) stands next to the rest of the factory; pumpjacks go on the nearest oil field the map has generated, up to
1000 tiles away, and a crude oil pipeline brings the oil in. Long pipes get a pump every 150 tiles (Factorio 2
stops fluid in longer pipelines) and a power line beside them for the pumps and pumpjacks. Engines (steel, pipes,
gears), advanced circuits (circuits, plastic, cable) and sulfur feed the final assemblers.

Production science (electric furnaces, productivity modules, rails) is the biggest plan: about 4,000
entities, 26 assemblers, two steel lines, the oil block for plastic and raw stone for the rails. Blocks that
feed two others (circuits, advanced circuits) send their belt through a splitter. It scans 200 tiles around
you instead of 128, because it needs more ore.

Utility science is laid out as a **main bus**: belts of iron plates, copper plates and intermediate
products (steel, plastic, circuits, engines, batteries, ...) run side by side, about 5,000 to 6,000 entities,
and each block takes what it needs through a splitter tap, from the north or south side. Blocks that take a small
share of a belt get priority at their tap; big consumers share evenly, so no block starves the ones behind it
while the belts fill. Ore columns feed the head of the bus (up to three per plate). The bus takes 25 to 35
minutes to fill before the packs come at full rate. Rail unloading at the bus head is planned for a later version.

**Robot mode** (Placement: Construction robots) lets construction robots build the plan. The plan then
also has roboports over the whole factory and a hub next to the power plant (roboport, 8 storage chests,
16 solar panels, 8 accumulators). Pressing Place builds the hub from your inventory, moves 200 construction
robots into it and every other item into its chests (the mod lists what is missing first), and places ghosts
in three stages: the power plant's core, then the rest of the power plant and the roboports on the way to it,
then the factory. With steam power the hub also keeps a coal reserve (200 per boiler) and robots keep the
boilers fed from it until the coal belts run. In game tests (300 robots) chemical science was built in 19
minutes and ran at 15.6/min; utility science took 29 to 47 minutes to build, and a far oil field (450 tiles)
takes longer still. It needs construction robotics, solar panels and accumulators researched.

**Oil by train.** When the nearest oil is more than 180 tiles away and rails, fluid wagons and train stops
are researched, the plan gets a train instead of a long pipeline: a loading station by the wells, an
unloading station with a storage tank by the factory, one track between them (straight, diagonal and curved
rails, routed around ore, water and cliffs), and a locomotive, a fluid wagon and a second locomotive facing
the other way, so the train shuttles between the two dead-end stations without a turning loop or signals.
Both locomotives are refuelled at the unloading station from chests (keep them stocked with coal; in robot
mode robots do it from the hub). In game tests the train carried the oil 395 and 506 tiles.

The buildings come from what you have researched:

| | Early game | Mid game | Late game |
|---|---|---|---|
| Needs | electric mining drill, automation, logistic science pack (for green), steam power | + automation 2, fast inserter, medium poles, steel furnace | + electric furnace (and solar, if you pick it) |
| Assemblers | assembling machine 1, inserters, small poles | assembling machine 2, fast inserters, medium poles | same as mid |
| Smelting | stone furnaces, coal belt side-loaded onto the ore belt | steel furnaces, coal by long-handed inserters | electric furnaces |
| Power | steam (default) | steam (default) | steam, or solar + accumulators |

Every plan has its own iron, copper and coal mining (no other ore under the drills), belts routed around water,
cliffs and buildings (A*, crossing belts underground once Logistics is researched) and one connected pole network.
When several blocks need the same plate, one larger mining column feeds them through a splitter hub (Logistics).
The mod tells you which recipes are missing before it plans.

## Options

* **Scan radius**: how far around you to look for ore (48 to 256 tiles, default 128).
* **Power**: steam (an offshore pump on the nearest usable shore, boilers, steam engines and a coal belt),
  solar (needs solar panels, accumulators and substations researched) or none (connect it to your own network).
* **Placement**: *Ghosts* (normal play) or *Instant* (only in cheat mode, the map editor, or when the
  map setting *Allow instant build* is on; instant placement uses no materials).

## Commands and remote interface

* `/fda-plan [radius] [product]`, `/fda-apply` (product: `electronic-circuit`, `automation-science-pack`, `logistic-science-pack`, `military-science-pack`, `chemical-science-pack`, `production-science-pack`, `utility-science-pack`, `plastic-bar`)
* `remote.call("factorio-design-ai", "plan", surface_index, {x=, y=}, radius, {power = "steam"}, product)` returns a plan
  (`{entities = {{name, x, y, w, h, dir, recipe}}, wires = {{i, j}}, notes = {...}}`) or `{error = msg}`.
* `remote.call("factorio-design-ai", "apply", plan, force_name, "ghost" | "instant")` places any plan,
  including one produced by an external tool.

## How it was tested

`mod/fda-modtest` is a test mod that sets a research state (early, mid, all), plans and places through the remote
interface on a fresh map, lets the factory run for 36,000 ticks and records production statistics, machine states
and diagnostics. `scripts/make_modtest_package.py` builds a Windows package that runs it with `--benchmark`.
All runs are in `reports/mod/`; v0.8 is the latest (utility science on 4 maps, 40-minute runs: 4.2 to 6.6/min over the last 5 minutes, the slowest still rising). The test also samples the belts at the bus taps (`PROBE` lines) to show where items stop. For oil products the test also records the map around the plan (`fda-scan.txt`) so failures can be replayed offline. In ghost mode the test
stands in for construction robots by reviving the ghosts and inserting the starting coal. The test builds by script,
so it does not check that you have the items in your inventory.

## Limits (v0.10)

* Eight products, each at a fixed rate per research stage. Space science is not planned.
* Planning takes 2 to 7 seconds for chemical and production science, 4 to 90 seconds for utility science (the ore columns for the bus are the slow part) and under 2.5 seconds for the rest; the game pauses meanwhile.
* The main bus fills slowly: utility science reaches its rate after 25 to 35 minutes.
* Robot mode: long belts (far coal) take the robots longest; 300 robots built a 5,000-entity utility factory in 30 to 50 minutes.
* The rail route search can make planning take up to 3 minutes for a far oil field.
* Trains burn coal from the refuelling chests; in robot mode the hub's coal reserve lasts about half an hour, then it needs more coal. When ore is short near you it stops after three factory sites and says so.
* Oil must be in the explored (generated) map. A small oil field may give less crude than needed (the plan says how much).
* Steam power needs water within about 200 tiles; coal belts can get long (100 to 400 tiles) when nearby coal is taken.
* Steam power needs a few coal by hand to start (boilers and burner inserters).
* Enemies are treated as obstacles, not cleared. Long pipelines and pumpjacks far away are easy targets.
* Ghost mode needs construction robots (or you) to build it; nothing is taken from your inventory.

## License

MIT. The mod contains no blueprints collected from third-party sites; the circuit block is generated by this project.
