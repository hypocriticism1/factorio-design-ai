"""Rule-based multi-label classification.

Signals: analysed contents (recipes, products, entity mix) and text (label, description,
book path, file name). Keywords include the Chinese folder vocabulary of
FactorioBlueprintsWarehouse. Every assigned label carries the rule that produced it so the
classification can be audited.
"""
from __future__ import annotations

import re

from ..gamedata import RAIL_LIKE, load

CATEGORIES = [
    "smelting", "circuits", "oil-processing", "science-packs", "intermediates", "modules", "rocket",
    "belt-balancer", "main-bus", "railway", "train-station", "rail-junction", "loading-station", "city-block",
    "mining", "power", "power-solar", "power-nuclear", "power-steam", "defense", "robot-logistics", "mall",
    "starter-base", "mid-game", "late-game", "megabase", "modular", "staged-build", "space-platform",
    "circuit-network-art", "misc",
]
PRIMARY_ORDER = ["space-platform", "megabase", "city-block", "starter-base", "science-packs", "circuits",
                 "oil-processing", "smelting", "rocket", "modules", "intermediates", "mall", "power", "defense",
                 "loading-station", "train-station", "rail-junction", "railway", "belt-balancer", "main-bus",
                 "mining", "robot-logistics", "circuit-network-art", "misc"]

SMELT_PRODUCTS = {"iron-plate", "copper-plate", "steel-plate", "stone-brick"}
CIRCUIT_PRODUCTS = {"electronic-circuit", "advanced-circuit", "processing-unit", "copper-cable"}
OIL_RECIPES = {"basic-oil-processing", "advanced-oil-processing", "coal-liquefaction", "heavy-oil-cracking",
               "light-oil-cracking", "plastic-bar", "sulfur", "sulfuric-acid", "lubricant", "solid-fuel-from-light-oil",
               "solid-fuel-from-heavy-oil", "solid-fuel-from-petroleum-gas", "simple-coal-liquefaction"}
INTERMEDIATES = {"engine-unit", "electric-engine-unit", "battery", "iron-gear-wheel", "pipe", "explosives",
                 "flying-robot-frame", "low-density-structure", "rocket-fuel", "plastic-bar", "sulfur",
                 "sulfuric-acid", "lubricant", "iron-stick", "concrete", "logistic-robot", "construction-robot"}
ROCKET = {"rocket-part", "low-density-structure", "rocket-fuel", "rocket-control-unit", "satellite"}

KEYWORDS = {
    "smelting": r"smelt|furnace|冶炼|熔炉|炼铁|炼铜|炼钢|铁板|铜板|钢板|石砖",
    "circuits": r"circuit board|green circuit|red circuit|blue circuit|electronic|processing unit|电路板|绿板|红板|蓝板|芯片|处理器",
    "oil-processing": r"\boil\b|refinery|cracking|plastic|sulfur|lubricant|石油|炼油|裂解|塑料|硫|润滑",
    "science-packs": r"science|research|科技瓶|科研|研究|[红绿蓝紫黄白黑]瓶",
    "belt-balancer": r"balanc|平衡|均衡",
    "main-bus": r"\bbus\b|总线",
    "railway": r"\brail|train|铁路|火车|列车|轨道",
    "train-station": r"station|train stop|车站|火车站|站台",
    "rail-junction": r"junction|intersection|crossing|roundabout|路口|交叉|环岛|立交",
    "loading-station": r"loader|unload|loading|装车|卸车|装货|卸货|上货|下货|装卸",
    "city-block": r"city ?block|城市块|城块|城市区块|方格",
    "mining": r"mining|miner|drill|采矿|矿机|挖矿|开采",
    "power": r"power|solar|nuclear|reactor|steam|电力|发电|太阳能|核电|蒸汽|电站",
    "defense": r"defen[cs]e|turret|wall|perimeter|防御|炮塔|城墙|军工",
    "robot-logistics": r"robot|roboport|logistic network|bot ?based|物流网络|机器人|无人机",
    "mall": r"\bmall\b|超市|建材",
    "starter-base": r"starter|early|bootstrap|起步|初期|开局|前期",
    "mid-game": r"mid[- ]?game|中期",
    "late-game": r"late[- ]?game|后期|终局",
    "megabase": r"mega ?base|巨型|超大|大型基地|spm",
    "modular": r"modular|module block|tileable|模块化|模块|可拓展|可扩展",
    "staged-build": r"\bstage|\bstep|\bphase|阶段|步骤|第.步",
    "circuit-network-art": r"\bart\b|pixel|lamp|display|clock|艺术|灯光|文字|像素|显示|时钟",
    "space-platform": r"space platform|platform|太空平台|飞船",
}
_KW = {k: re.compile(v, re.I) for k, v in KEYWORDS.items()}


def classify(analysis, text: str) -> tuple[str, list[str], dict]:
    """Return (primary, categories, reasons)."""
    gd = load()
    cats: dict[str, str] = {}
    a = analysis
    products = set(a.products)
    recipes = set(a.recipes)
    types = {}
    for n, c in a.entities.items():
        t = gd.entities.get(n, {}).get("type", "unknown")
        types[t] = types.get(t, 0) + c
    total = max(1, a.entity_count)
    crafting = sum(types.get(t, 0) for t in ("assembling-machine", "furnace", "rocket-silo"))
    furnaces = types.get("furnace", 0)
    rails = sum(c for n, c in a.entities.items() if RAIL_LIKE.search(n) and "signal" not in n)

    def add(cat, why):
        cats.setdefault(cat, why)

    if products & SMELT_PRODUCTS:
        add("smelting", "recipe produces plates/bricks")
    if furnaces >= 4 and furnaces >= 0.5 * max(1, crafting):
        add("smelting", f"{furnaces} furnaces dominate machines")
    if products & CIRCUIT_PRODUCTS:
        add("circuits", "recipe produces circuits")
    if recipes & OIL_RECIPES or "oil-refinery" in a.entities or "pumpjack" in a.entities:
        add("oil-processing", "oil recipes / refinery / pumpjack")
    if any(p.endswith("science-pack") for p in products):
        add("science-packs", "recipe produces science packs")
    if products & INTERMEDIATES:
        add("intermediates", "recipe produces intermediates")
    if any("module" in p for p in products):
        add("modules", "recipe produces modules")
    if products & ROCKET or "rocket-silo" in a.entities:
        add("rocket", "rocket parts / silo")
    belt_like = sum(a.belts.values())
    if crafting == 0 and a.entity_count <= 800 and belt_like >= 0.85 * total and \
            any(gd.entities.get(n, {}).get("type") == "splitter" for n in a.belts):
        add("belt-balancer", "only belts/undergrounds/splitters")
    if rails >= 0.3 * total or "train-stop" in a.entities:
        add("railway", "rails dominate or train stop present")
    if "train-stop" in a.entities:
        add("train-station", "train stop present")
        if a.inserters or types.get("container", 0) or types.get("logistic-container", 0) or types.get("pump", 0):
            add("loading-station", "train stop with inserters/chests/pumps")
    if rails and "train-stop" not in a.entities and (types.get("rail-signal", 0) + types.get("rail-chain-signal", 0)) >= 4 \
            and crafting == 0:
        add("rail-junction", "signalled rails without stations")
    drills = types.get("mining-drill", 0)
    if drills >= 2 and crafting == 0:
        add("mining", "mining drills without crafting machines")
    if types.get("solar-panel", 0) or types.get("accumulator", 0):
        add("power-solar", "solar panels/accumulators"); add("power", "power generation")
    if types.get("reactor", 0) or types.get("heat-pipe", 0) >= 10:
        add("power-nuclear", "reactor / heat pipes"); add("power", "power generation")
    if types.get("generator", 0) or types.get("boiler", 0):
        add("power-steam", "steam engine/turbine/boiler"); add("power", "power generation")
    turrets = sum(c for t, c in types.items() if t.endswith("turret"))
    walls = types.get("wall", 0) + types.get("gate", 0)
    if turrets >= 2 or (walls >= 20 and walls >= 0.3 * total):
        add("defense", "turrets/walls")
    if types.get("roboport", 0):
        add("robot-logistics", "roboports present")
    if len(recipes) >= 8 and any(gd.items.get(p, {}).get("place_result") for p in products):
        add("mall", "many recipes producing buildable items")
    if any(t.startswith("space-platform") for t in a.build_items) or types.get("thruster", 0) or \
            types.get("asteroid-collector", 0):
        add("space-platform", "platform tiles / thrusters / asteroid collectors")
    if a.entity_count >= 20000:
        add("megabase", f"{a.entity_count} entities")
    lamps_comb = types.get("lamp", 0) + sum(types.get(t, 0) for t in ("arithmetic-combinator", "decider-combinator",
                                                                          "constant-combinator", "display-panel"))
    if lamps_comb >= 0.5 * total and crafting == 0 and a.entity_count >= 10:
        add("circuit-network-art", "lamps/combinators dominate")

    # Keywords for content categories only count when supporting entities are present.
    has = lambda *ts: any(types.get(t, 0) for t in ts)
    support = {
        "smelting": has("furnace"),
        "circuits": crafting > 0,
        "oil-processing": has("assembling-machine", "mining-drill"),
        "science-packs": crafting > 0 or has("lab"),
        "railway": rails > 0 or has("train-stop"),
        "train-station": has("train-stop"),
        "rail-junction": rails > 0,
        "loading-station": has("train-stop") or (rails > 0 and bool(a.inserters)),
        "mining": has("mining-drill"),
        "power": has("solar-panel", "accumulator", "generator", "boiler", "reactor", "burner-generator",
                     "fusion-generator", "electric-energy-interface"),
        "defense": turrets > 0 or walls > 0,
        "robot-logistics": has("roboport"),
        "space-platform": "space-platform" in cats,
        "circuit-network-art": lamps_comb >= 0.3 * total,
        "mall": crafting >= 4,
        "belt-balancer": crafting == 0 and belt_like >= 0.6 * total,
        "main-bus": belt_like >= 50,
        "city-block": rails > 0,
        "megabase": a.entity_count >= 2000,
    }
    for cat, rx in _KW.items():
        if rx.search(text or "") and support.get(cat, True):
            add(cat, f"keyword /{rx.pattern[:30]}/")
    if "belt-balancer" in cats and crafting:
        cats.pop("belt-balancer")
    if "city-block" in cats and a.entity_count < 200:
        cats.pop("city-block")
    if not cats:
        add("misc", "no rule matched")
    ordered = [c for c in CATEGORIES if c in cats]
    primary = next((c for c in PRIMARY_ORDER if c in cats), ordered[0])
    if primary in ("power",) and "power-solar" in cats:
        primary = "power"
    return primary, ordered, cats
