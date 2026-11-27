"""Interfaces for Phase 2 (design optimisation). Phase 1 only defines and smoke-tests them.

DesignEngine  - anything that turns a request (item, rate, constraints) into blueprint strings:
                external auto-designers (Spaghettio, Factorio-SAT, ...) or our own generators.
DesignMetrics - the comparison record used to rank human vs generated designs. Every number
                is tagged with how it was obtained (theoretical / measured).
"""
from __future__ import annotations

import abc
from dataclasses import dataclass, field


@dataclass
class DesignRequest:
    item: str                                  # e.g. "electronic-circuit"
    rate_per_min: float | None = None          # target output
    inputs: list[str] = field(default_factory=list)   # items supplied on belts (e.g. plates)
    belt: str = "transport-belt"
    machine: str | None = None                 # e.g. "assembling-machine-2"
    dlc: list[str] = field(default_factory=list)       # [] = base game only
    max_width: int | None = None
    max_height: int | None = None
    objective: str = "area"                    # area | build_cost | power | throughput
    extra: dict = field(default_factory=dict)


@dataclass
class DesignResult:
    engine: str
    engine_version: str | None
    request: DesignRequest
    blueprint_strings: list[str]
    notes: list[str] = field(default_factory=list)
    generated: bool = True                     # always True: stored separately from collected designs


class DesignEngine(abc.ABC):
    name: str = "abstract"

    @abc.abstractmethod
    def available(self) -> tuple[bool, str]:
        """(usable, reason)."""

    @abc.abstractmethod
    def generate(self, req: DesignRequest) -> DesignResult:
        ...


@dataclass
class DesignMetrics:
    """Normalised comparison record (one row per blueprint in the catalogue)."""
    bp_id: str
    products: list[str]
    output_per_min: dict          # item -> rate
    output_kind: str              # "theoretical" | "measured"
    input_per_min: dict
    width: int
    height: int
    bbox_area: int
    occupied_area: int
    build_items: dict
    power_kw: float | None
    origin: str                   # "human" | "generated:<engine>"

    def per_area(self, item: str) -> float | None:
        r = self.output_per_min.get(item)
        return r / self.bbox_area if r and self.bbox_area else None

    def per_build_cost(self, item: str, cost: float) -> float | None:
        r = self.output_per_min.get(item)
        return r / cost if r and cost else None


def metrics_from_row(row: dict) -> DesignMetrics:
    return DesignMetrics(
        bp_id=row["id"], products=row.get("products") or [], output_per_min=row.get("theoretical_output") or {},
        output_kind="measured" if row.get("measured_output") else "theoretical",
        input_per_min=row.get("theoretical_input") or {}, width=row["width"], height=row["height"],
        bbox_area=row["bbox_area"], occupied_area=row["occupied_area"], build_items=row.get("build_items") or {},
        power_kw=row.get("estimated_power_kw"),
        origin="generated" if row.get("generated") else "human")


def compare_same_product(rows: list[dict], item: str) -> list[dict]:
    """Rank designs producing `item` by theoretical output per bounding-box tile."""
    out = []
    for r in rows:
        m = metrics_from_row(r)
        rate = m.output_per_min.get(item)
        if not rate:
            continue
        cost = sum(m.build_items.values())
        out.append({"id": m.bp_id, "label": r.get("label"), "rate_per_min": rate, "kind": m.output_kind,
                    "area": m.bbox_area, "rate_per_tile": round(rate / max(1, m.bbox_area), 4),
                    "build_items": cost, "rate_per_build_item": round(rate / max(1, cost), 4),
                    "power_kw": m.power_kw, "origin": m.origin})
    return sorted(out, key=lambda x: -x["rate_per_tile"])
