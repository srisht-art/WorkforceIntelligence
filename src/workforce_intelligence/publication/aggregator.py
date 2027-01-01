"""P2-4: Aggregate dataset builders for the 4 wi_report.agg_* tables (WI-AGG-001)."""

from collections import defaultdict
from dataclasses import dataclass
from decimal import Decimal, ROUND_HALF_UP
from statistics import median
from typing import Any

from workforce_intelligence.processing.transformer import derive_age_band, derive_tenure_band


@dataclass(frozen=True)
class AggregateBundle:
    workforce_overview: list[dict[str, Any]]
    attrition_by_role: list[dict[str, Any]]
    attrition_by_tenure: list[dict[str, Any]]
    compensation_performance: list[dict[str, Any]]
    tenure_career_development: list[dict[str, Any]]

    def validate_non_empty(self) -> None:
        if (
            not self.workforce_overview
            or not self.attrition_by_role
            or not self.attrition_by_tenure
            or not self.compensation_performance
            or not self.tenure_career_development
        ):
            raise ValueError("Empty aggregate dataset is not permitted (WI-PY-007 P2-4)")


def _pct(yes: int, no: int) -> Decimal | None:
    total = yes + no
    if total == 0:
        return None
    return ((Decimal(yes) * Decimal("100")) / Decimal(total)).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)


def build_aggregates(records: list[dict[str, Any]]) -> AggregateBundle:
    """Build all 4 aggregate datasets from ACCEPTED / ACCEPTED_WITH_WARNING payloads."""
    wo_groups: dict[tuple[str, int, str, str], list[str]] = defaultdict(list)
    dr_groups: dict[tuple[str, str], list[str]] = defaultdict(list)
    dt_groups: dict[tuple[str, str], list[str]] = defaultdict(list)
    cp_groups: dict[tuple[str, str, int], list[Decimal]] = defaultdict(list)
    tc_groups: dict[tuple[str, str, str], list[tuple[int, int]]] = defaultdict(list)

    for rec in records:
        dept = rec["Department"]
        lvl = rec["JobLevel"]
        gender = rec["Gender"]
        age_b = derive_age_band(rec["Age"])
        role = rec["JobRole"]
        ten_b = derive_tenure_band(rec["YearsAtCompany"])
        attr = rec["Attrition"]
        if attr not in ("Yes", "No"):
            raise ValueError(f"Invalid Attrition value in aggregate input: {attr!r}")
        rating = rec["PerformanceRating"]
        yac = rec["YearsAtCompany"]
        yslp = rec["YearsSinceLastPromotion"]

        wo_groups[(dept, lvl, gender, age_b)].append(attr)
        dr_groups[(dept, role)].append(attr)
        dt_groups[(dept, ten_b)].append(attr)
        if rec.get("MonthlyIncome") is None:
            raise ValueError("CP population assumption violated: NULL MonthlyIncome found")
        cp_groups[(dept, role, rating)].append(Decimal(str(rec["MonthlyIncome"])))
        tc_groups[(dept, role, ten_b)].append((yac, yslp))

    wo_rows = []
    for (dept, lvl, gender, age_b), attrs in sorted(wo_groups.items()):
        yes = sum(1 for a in attrs if a == "Yes")
        no = sum(1 for a in attrs if a == "No")
        wo_rows.append({
            "department": dept, "job_level": lvl, "gender": gender, "age_band": age_b,
            "headcount": yes + no, "attrition_yes_count": yes, "attrition_no_count": no,
            "attrition_share_pct": _pct(yes, no),
        })

    dr_rows = []
    for (dept, role), attrs in sorted(dr_groups.items()):
        yes = sum(1 for a in attrs if a == "Yes")
        no = sum(1 for a in attrs if a == "No")
        dr_rows.append({
            "department": dept, "job_role": role,
            "headcount": yes + no, "attrition_yes_count": yes, "attrition_no_count": no,
            "attrition_share_pct": _pct(yes, no),
        })

    dt_rows = []
    for (dept, ten_b), attrs in sorted(dt_groups.items()):
        yes = sum(1 for a in attrs if a == "Yes")
        no = sum(1 for a in attrs if a == "No")
        dt_rows.append({
            "department": dept, "tenure_band": ten_b,
            "headcount": yes + no, "attrition_yes_count": yes, "attrition_no_count": no,
            "attrition_share_pct": _pct(yes, no),
        })

    cp_rows = []
    for (dept, role, rating), incomes in sorted(cp_groups.items()):
        cnt = len(incomes)
        total_inc = sum(incomes, Decimal("0.00"))
        mean_inc = (total_inc / Decimal(cnt)).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
        med_inc = Decimal(str(median(incomes))).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
        cp_rows.append({
            "department": dept, "job_role": role, "performance_rating": rating,
            "eligible_employee_count": cnt, "sum_monthly_income": total_inc,
            "mean_monthly_income": mean_inc, "median_monthly_income": med_inc,
        })

    tc_rows = []
    for (dept, role, ten_b), pairs in sorted(tc_groups.items()):
        cnt = len(pairs)
        sum_yac = sum(p[0] for p in pairs)
        sum_yslp = sum(p[1] for p in pairs)
        tc_rows.append({
            "department": dept, "job_role": role, "tenure_band": ten_b,
            "headcount": cnt, "sum_years_at_company": sum_yac,
            "mean_years_at_company": (Decimal(sum_yac) / Decimal(cnt)).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP),
            "sum_years_since_last_promotion": sum_yslp,
            "mean_years_since_last_promotion": (Decimal(sum_yslp) / Decimal(cnt)).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP),
        })

    bundle = AggregateBundle(wo_rows, dr_rows, dt_rows, cp_rows, tc_rows)
    bundle.validate_non_empty()
    return bundle
