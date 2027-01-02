"""Published subtotals must not expose 1 to 9 hidden people."""

import random
from collections import defaultdict

import pytest

from workforce_intelligence.privacy.suppression import apply_privacy_gate_to_bundle
from workforce_intelligence.publication.aggregator import build_aggregates

ROLES = {
    "Human Resources": ["Human Resources", "Manager"],
    "Research & Development": ["Research Scientist", "Laboratory Technician", "Manager", "Research Director"],
    "Sales": ["Sales Executive", "Sales Representative", "Manager"],
}


def _records(seed: int) -> list[dict]:
    rng = random.Random(seed)
    out = []
    for _ in range(1470):
        dept = rng.choices(list(ROLES), weights=[4, 65, 31])[0]
        years = rng.choices(range(16), weights=[5, 12, 9, 9, 8, 14, 5, 6, 5, 6, 8, 3, 2, 2, 2, 4])[0]
        out.append({
            "Department": dept, "JobRole": rng.choice(ROLES[dept]), "JobLevel": rng.randint(1, 5),
            "Gender": rng.choice(["Female", "Male"]), "Age": rng.randint(18, 60),
            "Attrition": "Yes" if rng.random() < 0.16 else "No",
            "PerformanceRating": 4 if rng.random() < 0.15 else 3,
            "MonthlyIncome": rng.randint(1000, 20000), "YearsAtCompany": years,
            "YearsSinceLastPromotion": rng.randint(0, years),
        })
    return out


def _sum(rows, field, keys):
    totals = defaultdict(int)
    for r in rows:
        totals[tuple(r[k] for k in keys)] += r[field] or 0
    return totals


@pytest.mark.parametrize("seed", range(5))
def test_subtotals_never_expose_small_groups(seed):
    b = apply_privacy_gate_to_bundle(build_aggregates(_records(seed)))
    checks = [
        (b.attrition_by_role, b.compensation_performance, "eligible_employee_count", ["department", "job_role"]),
        (b.attrition_by_role, b.tenure_career_development, "headcount", ["department", "job_role"]),
        (b.attrition_by_tenure, b.tenure_career_development, "headcount", ["department", "tenure_band"]),
    ]
    for parents, children, field, keys in checks:
        shown = _sum(children, field, keys)
        for p in parents:
            if p["headcount"] is not None:
                gap = p["headcount"] - shown[tuple(p[k] for k in keys)]
                assert not 0 < gap < 10, (keys, [p[k] for k in keys], gap)
    assert any(r["headcount"] is not None for r in b.attrition_by_role)


def test_groups_with_no_leavers_hide_both_counts():
    records = _records(0)
    for r in records:
        if r["JobRole"] == "Manager":
            r["Attrition"] = "No"
    b = apply_privacy_gate_to_bundle(build_aggregates(records))
    for rows in (b.workforce_overview, b.attrition_by_role, b.attrition_by_tenure):
        for r in rows:
            assert r["attrition_yes_count"] != 0
            assert r["attrition_no_count"] != 0
    assert any(r["attrition_yes_count"] is not None for r in b.attrition_by_role)
