"""Reconciliation engine: make the production numbers prove themselves.

The counting lines measure three points — (P1) fryer/cooling output (raw
cakes), (P2) packing output (bags), (P3) the carton sealing line (cartons) —
plus the reject stream at each stage. Those measurements must satisfy simple
identities:

- bags in sealed cartons == cartons x bags-per-carton, per SKU;
- bags packed <= raw cakes that survived the raw stage;
- waste per stage == input - output, and can never be negative.

When the measured numbers violate an identity beyond tolerance, this engine
returns INTEGRITY ALERTS with the reason and the figures involved, and marks
the result not-ok. Callers must not publish figures from a not-ok result as
production truth — the dashboard surfaces the alert and points at the count
point to check instead (design doc, section 4). Inconsistent numbers are
never silently emitted as if they were consistent.

The bags-per-carton table is factory-confirmed (Beef 40, Jumbo 100 g 40,
Fried Noodles 80 g 40, Supermi 48) and editable per SKU: pass an override
table, or per-SKU entries in the snapshot, when a line runs something else.
"""

import re
from dataclasses import dataclass, field
from typing import Dict, List, Optional

#: Factory-confirmed bags per carton, keyed by normalised SKU name.
BAGS_PER_CARTON: Dict[str, int] = {
    "beef": 40,
    "jumbo": 40,
    "jumbo 100g": 40,
    "fried noodles": 40,
    "fried noodles 80g": 40,
    "supermi": 48,
}

# Alert codes (stable strings; the dashboard keys off these).
BAGS_CARTON_MISMATCH = "bags_carton_mismatch"
BAGS_EXCEED_CAKES = "bags_exceed_cakes"
NEGATIVE_WASTE = "negative_waste"
SKU_MIX_MISMATCH = "sku_mix_mismatch"
UNKNOWN_SKU = "unknown_sku"


def normalise_sku(sku: str) -> str:
    """Normalise an operator-facing SKU label to its table key."""
    key = " ".join(str(sku).strip().lower().replace("_", " ").split())
    # Collapse spaced size suffixes generically ("70 g" -> "70g",
    # "100 g" -> "100g", "56 g" -> "56g", ...) so every factory size
    # label an operator might type resolves to its table key.
    key = re.sub(r"(\d)\s+g\b", r"\1g", key)
    aliases = {
        "beef 70g": "beef",
        "jumbo 100g": "jumbo 100g",
        "jumbo beef": "jumbo 100g",
        "jumbo beef 100g": "jumbo 100g",
        "fried noodles 80g": "fried noodles 80g",
        "mi goreng": "fried noodles 80g",
        "mi goreng 80g": "fried noodles 80g",
        "supermi 56g": "supermi",
    }
    return aliases.get(key, key)


@dataclass(frozen=True)
class Tolerance:
    """How much measurement slack an identity may have before it alerts.

    The allowed slack for a check is ``max(abs_count, rel_fraction * reference)``
    where the reference is the larger figure in the identity.
    """

    abs_count: int = 2
    rel_fraction: float = 0.005

    def allows(self, discrepancy: float, reference: float) -> bool:
        return abs(discrepancy) <= max(self.abs_count, self.rel_fraction * abs(reference))


@dataclass
class ProductionSnapshot:
    """Measured counts for one accounting window (e.g. a shift or an hour).

    raw_cakes:       P1 count — every cake that left fryer/cooling.
    raw_rejects:     reject stream at the raw stage (broken/burnt cakes).
    bags:            P2 count — bags that left packing.
    packing_rejects: reject stream at packing (bad seals, underweight, ...).
    cartons_sealed:  P3 count — cartons sealed.
    sku_mix:         cartons sealed per SKU label; should sum to
                     ``cartons_sealed``. Required for the bags/cartons
                     identity whenever cartons were sealed.
    bags_per_carton: optional per-SKU overrides of the factory table.
    """

    raw_cakes: int
    raw_rejects: int
    bags: int
    packing_rejects: int
    cartons_sealed: int
    sku_mix: Dict[str, int] = field(default_factory=dict)
    bags_per_carton: Dict[str, int] = field(default_factory=dict)


@dataclass(frozen=True)
class IntegrityAlert:
    """One broken identity, with the figures that break it."""

    code: str
    message: str
    figures: Dict[str, float]


@dataclass
class ReconciliationResult:
    """Outcome of reconciling one snapshot.

    ``ok`` is False whenever any identity is broken beyond tolerance; in
    that case ``alerts`` explains why and the figures must be treated as
    unverified, not published as production truth.
    """

    ok: bool
    alerts: List[IntegrityAlert]
    cakes_available: int  # raw_cakes - raw_rejects: input to packing
    expected_bags_in_cartons: Optional[int]  # sum(cartons_sku * per-SKU count)
    unpacked_bags: Optional[int]  # bags - expected bags in cartons
    waste_by_stage: Dict[str, int]  # {"raw": n, "packing": n, "cartoning": n}
    waste_total: int

    def figures(self) -> Dict[str, object]:
        return {
            "ok": self.ok,
            "cakes_available": self.cakes_available,
            "expected_bags_in_cartons": self.expected_bags_in_cartons,
            "unpacked_bags": self.unpacked_bags,
            "waste_by_stage": dict(self.waste_by_stage),
            "waste_total": self.waste_total,
            "alerts": [
                {"code": a.code, "message": a.message, "figures": a.figures}
                for a in self.alerts
            ],
        }


class Reconciler:
    """Checks ProductionSnapshots against the production identities."""

    def __init__(
        self,
        bags_per_carton: Optional[Dict[str, int]] = None,
        tolerance: Optional[Tolerance] = None,
    ) -> None:
        table = dict(BAGS_PER_CARTON)
        if bags_per_carton:
            for sku, n in bags_per_carton.items():
                table[normalise_sku(sku)] = int(n)
        self.bags_per_carton = table
        self.tolerance = tolerance or Tolerance()

    def _per_carton(self, snapshot: ProductionSnapshot, sku_key: str) -> Optional[int]:
        overrides = {
            normalise_sku(k): int(v) for k, v in snapshot.bags_per_carton.items()
        }
        if sku_key in overrides:
            return overrides[sku_key]
        return self.bags_per_carton.get(sku_key)

    def reconcile(self, snapshot: ProductionSnapshot) -> ReconciliationResult:
        tol = self.tolerance
        alerts: List[IntegrityAlert] = []

        for name, value in (
            ("raw_cakes", snapshot.raw_cakes),
            ("raw_rejects", snapshot.raw_rejects),
            ("bags", snapshot.bags),
            ("packing_rejects", snapshot.packing_rejects),
            ("cartons_sealed", snapshot.cartons_sealed),
        ):
            if value < 0:
                raise ValueError(f"{name} must be >= 0, got {value}")

        # -- Stage 1: raw. Waste here is the reject stream itself; the
        # identity that can break is rejects exceeding production.
        cakes_available = snapshot.raw_cakes - snapshot.raw_rejects
        if cakes_available < 0 and not tol.allows(cakes_available, snapshot.raw_cakes):
            alerts.append(
                IntegrityAlert(
                    NEGATIVE_WASTE,
                    "raw stage: rejects exceed cakes produced "
                    f"({snapshot.raw_rejects} rejects vs {snapshot.raw_cakes} cakes)",
                    {"raw_cakes": snapshot.raw_cakes, "raw_rejects": snapshot.raw_rejects},
                )
            )

        # -- Stage 2: packing. Output is bags + packing rejects; waste is
        # what went in and came out as neither.
        packing_waste = cakes_available - snapshot.bags - snapshot.packing_rejects
        if snapshot.bags > cakes_available and not tol.allows(
            snapshot.bags - cakes_available, snapshot.bags
        ):
            alerts.append(
                IntegrityAlert(
                    BAGS_EXCEED_CAKES,
                    "packing produced more bags than cakes available "
                    f"({snapshot.bags} bags vs {cakes_available} cakes after raw rejects)",
                    {"bags": snapshot.bags, "cakes_available": cakes_available},
                )
            )
        if packing_waste < 0 and not tol.allows(packing_waste, cakes_available):
            alerts.append(
                IntegrityAlert(
                    NEGATIVE_WASTE,
                    "packing stage: bags + rejects exceed cakes in "
                    f"(waste would be {packing_waste})",
                    {
                        "cakes_available": cakes_available,
                        "bags": snapshot.bags,
                        "packing_rejects": snapshot.packing_rejects,
                    },
                )
            )

        # -- Stage 3: cartoning. Bags sealed into cartons must match the
        # per-SKU expectation.
        expected_bags: Optional[int] = None
        unpacked_bags: Optional[int] = None
        if snapshot.cartons_sealed > 0 or snapshot.sku_mix:
            mix_total = sum(snapshot.sku_mix.values())
            if mix_total != snapshot.cartons_sealed:
                alerts.append(
                    IntegrityAlert(
                        SKU_MIX_MISMATCH,
                        "per-SKU carton counts do not add up to cartons sealed "
                        f"({mix_total} in the mix vs {snapshot.cartons_sealed} sealed)",
                        {"sku_mix_total": mix_total, "cartons_sealed": snapshot.cartons_sealed},
                    )
                )
            expected = 0
            unknown: List[str] = []
            for sku, cartons in snapshot.sku_mix.items():
                per = self._per_carton(snapshot, normalise_sku(sku))
                if per is None:
                    unknown.append(sku)
                else:
                    expected += cartons * per
            if unknown:
                alerts.append(
                    IntegrityAlert(
                        UNKNOWN_SKU,
                        "no bags-per-carton figure for SKU(s): " + ", ".join(sorted(unknown)),
                        {"unknown_skus": len(unknown)},
                    )
                )
            else:
                expected_bags = expected
                unpacked_bags = snapshot.bags - expected
                if not tol.allows(unpacked_bags, max(snapshot.bags, expected)):
                    alerts.append(
                        IntegrityAlert(
                            BAGS_CARTON_MISMATCH,
                            "bags packed do not match cartons sealed x bags-per-carton "
                            f"({snapshot.bags} bags vs {expected} expected from "
                            f"{snapshot.cartons_sealed} cartons)",
                            {
                                "bags": snapshot.bags,
                                "expected_bags": expected,
                                "discrepancy": unpacked_bags,
                                "cartons_sealed": snapshot.cartons_sealed,
                            },
                        )
                    )

        waste_by_stage = {
            "raw": snapshot.raw_rejects,
            "packing": snapshot.packing_rejects + max(packing_waste, 0),
            # Bags packed but not sealed into cartons are stage-3 loss/WIP;
            # a negative figure is already covered by the mismatch alert.
            "cartoning": max(unpacked_bags, 0) if unpacked_bags is not None else 0,
        }
        return ReconciliationResult(
            ok=not alerts,
            alerts=alerts,
            cakes_available=cakes_available,
            expected_bags_in_cartons=expected_bags,
            unpacked_bags=unpacked_bags,
            waste_by_stage=waste_by_stage,
            waste_total=sum(waste_by_stage.values()),
        )
