"""P2-3: OD-06 primary and iterative complementary suppression (T=10, T_income=10)."""

from dataclasses import dataclass
from typing import Iterable


T_GENERAL = 10
T_INCOME = 10


@dataclass(frozen=True)
class Cell:
    view_name: str
    dimension_tuple: tuple[str, ...]
    count: int


def apply_primary_and_complementary_suppression(
    cells: list[Cell],
    equations: list[list[tuple[str, tuple[str, ...]]]],
    threshold: int = T_GENERAL,
) -> set[tuple[str, tuple[str, ...]]]:
    """Return set of (view_name, dimension_tuple) keys that must be suppressed (NULL).

    Uses lexicographical dimension_tuple tie-breaking for deterministic complementary suppression.
    """
    cell_map = {(c.view_name, c.dimension_tuple): c.count for c in cells}
    suppressed: set[tuple[str, tuple[str, ...]]] = {
        key for key, cnt in cell_map.items() if 0 < cnt < threshold
    }

    changed = True
    while changed:
        changed = False
        for eq_keys in equations:
            eq_suppressed = [k for k in eq_keys if k in suppressed]
            if len(eq_suppressed) == 1:
                candidates = [
                    (cell_map[k], k)
                    for k in eq_keys
                    if k not in suppressed and cell_map.get(k, 0) > 0
                ]
                if candidates:
                    # Smallest non-zero count, tie-broken lexicographically by dimension_tuple
                    candidates.sort(key=lambda item: (item[0], item[1][1], item[1][0]))
                    suppressed.add(candidates[0][1])
                    changed = True
    return suppressed


def suppress_income_unit(
    eligible_count: int | None,
    mean_val: object,
    median_val: object,
    is_complementary_suppressed: bool = False,
    threshold: int = T_INCOME,
) -> tuple[int | None, object, object]:
    """Suppress (eligible_employee_count, mean, median) together as one disclosure unit (NULL, never 0)."""
    if eligible_count is None or is_complementary_suppressed or (0 < eligible_count < threshold):
        return (None, None, None)
    return (eligible_count, mean_val, median_val)


def _within_view_equations(cells: list[Cell]) -> list[list[tuple[str, tuple[str, ...]]]]:
    """Build valid within-view additive equations grouped by (view_name, department)."""
    by_dept: dict[tuple[str, str], list[tuple[str, tuple[str, ...]]]] = {}
    for c in cells:
        dept = c.dimension_tuple[0]
        by_dept.setdefault((c.view_name, dept), []).append((c.view_name, c.dimension_tuple))
    return [keys for keys in by_dept.values() if len(keys) > 1]


def apply_privacy_gate_to_bundle(bundle: object) -> object:
    """Apply OD-06 primary + iterative complementary suppression across all 4 views, returning a new AggregateBundle."""
    from workforce_intelligence.privacy.verifier import (
        verify_no_single_cell_subtraction,
        verify_no_small_cells_exposed,
    )
    from workforce_intelligence.privacy.verifier import PrivacyVerificationError
    from workforce_intelligence.publication.aggregator import AggregateBundle

    assert isinstance(bundle, AggregateBundle)

    wo_cells = [
        Cell("vw_workforce_overview", (str(r["department"]), str(r["job_level"]), str(r["gender"]), str(r["age_band"])), int(r["headcount"]))
        for r in bundle.workforce_overview
    ]
    dr_cells = [
        Cell("vw_attrition_by_role", (str(r["department"]), str(r["job_role"])), int(r["headcount"]))
        for r in bundle.attrition_by_role
    ]
    dt_cells = [
        Cell("vw_attrition_by_tenure", (str(r["department"]), str(r["tenure_band"])), int(r["headcount"]))
        for r in bundle.attrition_by_tenure
    ]
    cp_cells = [
        Cell("vw_compensation_performance", (str(r["department"]), str(r["job_role"]), str(r["performance_rating"])), int(r["eligible_employee_count"]))
        for r in bundle.compensation_performance
    ]
    tc_cells = [
        Cell("vw_tenure_career_development", (str(r["department"]), str(r["job_role"]), str(r["tenure_band"])), int(r["headcount"]))
        for r in bundle.tenure_career_development
    ]

    wo_attr_cells = [
        Cell("vw_workforce_overview:attrition_yes", (str(r["department"]), str(r["job_level"]), str(r["gender"]), str(r["age_band"])), int(r["attrition_yes_count"]))
        for r in bundle.workforce_overview
    ] + [
        Cell("vw_workforce_overview:attrition_no", (str(r["department"]), str(r["job_level"]), str(r["gender"]), str(r["age_band"])), int(r["attrition_no_count"]))
        for r in bundle.workforce_overview
    ]
    dr_attr_cells = [
        Cell("vw_attrition_by_role:attrition_yes", (str(r["department"]), str(r["job_role"])), int(r["attrition_yes_count"]))
        for r in bundle.attrition_by_role
    ] + [
        Cell("vw_attrition_by_role:attrition_no", (str(r["department"]), str(r["job_role"])), int(r["attrition_no_count"]))
        for r in bundle.attrition_by_role
    ]
    dt_attr_cells = [
        Cell("vw_attrition_by_tenure:attrition_yes", (str(r["department"]), str(r["tenure_band"])), int(r["attrition_yes_count"]))
        for r in bundle.attrition_by_tenure
    ] + [
        Cell("vw_attrition_by_tenure:attrition_no", (str(r["department"]), str(r["tenure_band"])), int(r["attrition_no_count"]))
        for r in bundle.attrition_by_tenure
    ]

    all_cells = wo_cells + dr_cells + dt_cells + cp_cells + tc_cells + wo_attr_cells + dr_attr_cells + dt_attr_cells
    all_eqs = build_all_equations(bundle)
    global_sup = apply_global_complementary_suppression(all_cells, all_eqs, threshold=T_GENERAL)
    wo_sup = {k for k in global_sup if k[0] == "vw_workforce_overview"}
    dr_sup = {k for k in global_sup if k[0] == "vw_attrition_by_role"}
    dt_sup = {k for k in global_sup if k[0] == "vw_attrition_by_tenure"}
    cp_sup = {k for k in global_sup if k[0] == "vw_compensation_performance"}
    tc_sup = {k for k in global_sup if k[0] == "vw_tenure_career_development"}

    hidden_attr = {(k[0].split(":")[0], k[1]) for k in global_sup if ":" in k[0]}

    new_wo = []
    for r in bundle.workforce_overview:
        key = ("vw_workforce_overview", (str(r["department"]), str(r["job_level"]), str(r["gender"]), str(r["age_band"])))
        if key in wo_sup:
            new_wo.append({**r, "headcount": None, "attrition_yes_count": None, "attrition_no_count": None, "attrition_share_pct": None})
        else:
            if key in hidden_attr:
                new_wo.append({**r, "attrition_yes_count": None, "attrition_no_count": None, "attrition_share_pct": None})
            else:
                new_wo.append(dict(r))

    new_dr = []
    for r in bundle.attrition_by_role:
        key = ("vw_attrition_by_role", (str(r["department"]), str(r["job_role"])))
        if key in dr_sup:
            new_dr.append({**r, "headcount": None, "attrition_yes_count": None, "attrition_no_count": None, "attrition_share_pct": None})
        else:
            if key in hidden_attr:
                new_dr.append({**r, "attrition_yes_count": None, "attrition_no_count": None, "attrition_share_pct": None})
            else:
                new_dr.append(dict(r))

    new_dt = []
    for r in bundle.attrition_by_tenure:
        key = ("vw_attrition_by_tenure", (str(r["department"]), str(r["tenure_band"])))
        if key in dt_sup:
            new_dt.append({**r, "headcount": None, "attrition_yes_count": None, "attrition_no_count": None, "attrition_share_pct": None})
        else:
            if key in hidden_attr:
                new_dt.append({**r, "attrition_yes_count": None, "attrition_no_count": None, "attrition_share_pct": None})
            else:
                new_dt.append(dict(r))
    new_cp = [
        {**r, "eligible_employee_count": None, "sum_monthly_income": None, "mean_monthly_income": None, "median_monthly_income": None}
        if ("vw_compensation_performance", (str(r["department"]), str(r["job_role"]), str(r["performance_rating"]))) in cp_sup
        else dict(r)
        for r in bundle.compensation_performance
    ]
    new_tc = [
        {
            **r,
            "headcount": None,
            "sum_years_at_company": None,
            "mean_years_at_company": None,
            "sum_years_since_last_promotion": None,
            "mean_years_since_last_promotion": None,
        }
        if ("vw_tenure_career_development", (str(r["department"]), str(r["job_role"]), str(r["tenure_band"]))) in tc_sup
        else dict(r)
        for r in bundle.tenure_career_development
    ]

    from workforce_intelligence.privacy.verifier import verify_transformed_bundle

    transformed = AggregateBundle(new_wo, new_dr, new_dt, new_cp, new_tc)
    verify_transformed_bundle(transformed, all_eqs)
    return transformed


def find_uniquely_reconstructible_vars(
    equations: list[dict[tuple[str, tuple[str, ...]], int]],
    suppressed: set[tuple[str, tuple[str, ...]]],
) -> set[tuple[str, tuple[str, ...]]]:
    """Return suppressed keys uniquely determined by exact Fraction RREF of A*x = b."""
    from fractions import Fraction

    vars_list = sorted(suppressed)
    if not vars_list:
        return set()
    var_idx = {v: i for i, v in enumerate(vars_list)}
    n = len(vars_list)

    matrix: list[list[Fraction]] = []
    for eq in equations:
        row = [Fraction(0)] * n
        has_nz = False
        for k, coeff in eq.items():
            if k in var_idx and coeff != 0:
                row[var_idx[k]] = Fraction(coeff)
                has_nz = True
        if has_nz:
            matrix.append(row)

    if not matrix:
        return set()

    # Exact Fraction RREF
    r = 0
    m = len(matrix)
    for c in range(n):
        pivot = next((i for i in range(r, m) if matrix[i][c] != 0), None)
        if pivot is None:
            continue
        matrix[r], matrix[pivot] = matrix[pivot], matrix[r]
        pv = matrix[r][c]
        matrix[r] = [v / pv for v in matrix[r]]
        for i in range(m):
            if i != r and matrix[i][c] != 0:
                factor = matrix[i][c]
                matrix[i] = [matrix[i][j] - factor * matrix[r][j] for j in range(n)]
        r += 1
        if r == m:
            break

    reconstructible: set[tuple[str, tuple[str, ...]]] = set()
    for row in matrix:
        nz_cols = [j for j, val in enumerate(row) if val != 0]
        if len(nz_cols) == 1:
            reconstructible.add(vars_list[nz_cols[0]])
    return reconstructible


_ATTR_VIEWS = ("vw_workforce_overview", "vw_attrition_by_role", "vw_attrition_by_tenure")


def _close_attrition(suppressed: set, cell_map: dict) -> None:
    """Hide leavers and stayers together, and hide both when the headcount is hidden."""
    for view, dt in list(suppressed):
        base = view.split(":")[0]
        if base not in _ATTR_VIEWS:
            continue
        for suffix in (":attrition_yes", ":attrition_no"):
            if (base + suffix, dt) in cell_map:
                suppressed.add((base + suffix, dt))


def find_small_hidden_sums(equations: list, suppressed: set, cell_map: dict, threshold: int = T_GENERAL) -> list:
    """Return (hidden_side, other_side) where a fully visible total exposes 1..threshold-1 hidden people."""
    found = []
    for eq in equations:
        plus = [k for k, c in eq.items() if c > 0]
        minus = [k for k, c in eq.items() if c < 0]
        for side, other in ((plus, minus), (minus, plus)):
            if any(k in suppressed for k in other):
                continue
            hidden = sum(cell_map.get(k, 0) for k in side if k in suppressed)
            zero_leavers = any(":attrition_" in k[0] and k in suppressed for k in side)
            if hidden < threshold and (hidden > 0 or zero_leavers):
                found.append((side, other))
    return found


def _restore_unneeded(equations: list, suppressed: set, cell_map: dict, threshold: int) -> set:
    """Show again every complementary cell that is not needed, largest groups first."""
    units: dict = {}
    for view, dt in suppressed:
        base, _, part = view.partition(":")
        units.setdefault((base, dt, bool(part)), []).append((view, dt))
    for keys in sorted(units.values(), key=lambda u: (-max(cell_map.get(k, 0) for k in u), sorted(u))):
        if any(0 < cell_map.get(k, 0) < threshold for k in keys) or _zero_attrition_keys(cell_map) & set(keys):
            continue
        trial = suppressed - set(keys)
        closed = set(trial)
        _close_attrition(closed, cell_map)
        if (
            closed == trial
            and not find_small_hidden_sums(equations, trial, cell_map, threshold)
            and not find_uniquely_reconstructible_vars(equations, trial)
        ):
            suppressed = trial
    return suppressed


def _zero_attrition_keys(cell_map: dict) -> set:
    """A group with no leavers, or no stayers, reveals what every member did."""
    return {k for k, cnt in cell_map.items() if cnt == 0 and ":attrition_" in k[0]}


def apply_global_complementary_suppression(
    cells: list[Cell],
    equations: list[dict[tuple[str, tuple[str, ...]], int]],
    threshold: int = T_GENERAL,
) -> set[tuple[str, tuple[str, ...]]]:
    """Suppress until no hidden cell, or small sum of hidden cells, can be derived from published totals."""
    from workforce_intelligence.privacy.verifier import PrivacyVerificationError

    cell_map = {(c.view_name, c.dimension_tuple): c.count for c in cells}
    suppressed: set[tuple[str, tuple[str, ...]]] = {
        key for key, cnt in cell_map.items() if 0 < cnt < threshold
    } | _zero_attrition_keys(cell_map)

    while True:
        _close_attrition(suppressed, cell_map)
        small = find_small_hidden_sums(equations, suppressed, cell_map, threshold)
        if small:
            side, other = small[0]
            pool = [k for k in side if k not in suppressed and cell_map.get(k, 0) > 0] or [
                k for k in other if cell_map.get(k, 0) > 0
            ]
            if not pool:
                raise PrivacyVerificationError(f"Fail-closed: no complementary suppression candidate for small hidden sum in {side}")
            suppressed.add(min(pool, key=lambda k: (cell_map[k], k[1], k[0])))
            continue

        recon = find_uniquely_reconstructible_vars(equations, suppressed)
        if not recon:
            return _restore_unneeded(equations, suppressed, cell_map, threshold)

        candidates: list[tuple[int, tuple[str, ...], str]] = []
        for eq in equations:
            if any(k in recon for k in eq):
                for k in eq:
                    if k not in suppressed and cell_map.get(k, 0) > 0:
                        candidates.append((cell_map[k], k[1], k[0]))

        if not candidates:
            raise PrivacyVerificationError(
                f"Fail-closed: no complementary suppression candidate for reconstructible cells {sorted(recon)}"
            )

        candidates.sort()
        chosen = (candidates[0][2], candidates[0][1])
        suppressed.add(chosen)


def build_all_equations(bundle: object) -> list[dict[tuple[str, tuple[str, ...]], int]]:
    """Build cross-view equivalence equations (WO, by_role, by_tenure, CP, TC) and attrition identities."""
    from workforce_intelligence.privacy.verifier import PrivacyVerificationError
    from workforce_intelligence.publication.aggregator import AggregateBundle

    assert isinstance(bundle, AggregateBundle)
    equations: list[dict[tuple[str, tuple[str, ...]], int]] = []

    wo_by_dept: dict[str, list[tuple[str, tuple[str, ...]]]] = {}
    for r in bundle.workforce_overview:
        dt = (str(r["department"]), str(r["job_level"]), str(r["gender"]), str(r["age_band"]))
        wo_by_dept.setdefault(dt[0], []).append(("vw_workforce_overview", dt))

    dr_by_dept: dict[str, list[tuple[str, tuple[str, ...]]]] = {}
    for r in bundle.attrition_by_role:
        dt = (str(r["department"]), str(r["job_role"]))
        dr_by_dept.setdefault(dt[0], []).append(("vw_attrition_by_role", dt))

    dt_by_dept: dict[str, list[tuple[str, tuple[str, ...]]]] = {}
    for r in bundle.attrition_by_tenure:
        dt = (str(r["department"]), str(r["tenure_band"]))
        dt_by_dept.setdefault(dt[0], []).append(("vw_attrition_by_tenure", dt))

    tc_by_dept: dict[str, list[tuple[str, tuple[str, ...]]]] = {}
    for r in bundle.tenure_career_development:
        dt = (str(r["department"]), str(r["job_role"]), str(r["tenure_band"]))
        tc_by_dept.setdefault(dt[0], []).append(("vw_tenure_career_development", dt))

    cp_by_dept: dict[str, list[tuple[str, tuple[str, ...]]]] = {}
    for r in bundle.compensation_performance:
        dt = (str(r["department"]), str(r["job_role"]), str(r["performance_rating"]))
        cp_by_dept.setdefault(dt[0], []).append(("vw_compensation_performance", dt))

    depts = set(wo_by_dept)
    for name, m in [("by_role", dr_by_dept), ("by_tenure", dt_by_dept), ("TC", tc_by_dept), ("CP", cp_by_dept)]:
        if set(m) != depts:
            raise PrivacyVerificationError(f"Cross-view department mismatch between WO and {name}")

    for dept in depts:
        for other in (dr_by_dept[dept], dt_by_dept[dept], tc_by_dept[dept], cp_by_dept[dept]):
            eq = {m: 1 for m in wo_by_dept[dept]}
            for m in other:
                eq[m] = -1
            equations.append(eq)
        eq_rt = {m: 1 for m in dr_by_dept[dept]}
        for m in dt_by_dept[dept]:
            eq_rt[m] = -1
        equations.append(eq_rt)

    # Finer totals: job role and tenure band subtotals are published too
    def link(parent: tuple, children: list) -> None:
        if children:
            equations.append({parent: 1, **{c: -1 for c in children}})

    for parents in dr_by_dept.values():
        for view, (dept, role) in parents:
            for child_map in (cp_by_dept, tc_by_dept):
                link((view, (dept, role)), [k for k in child_map[dept] if k[1][1] == role])
    for parents in dt_by_dept.values():
        for view, (dept, band) in parents:
            link((view, (dept, band)), [k for k in tc_by_dept[dept] if k[1][2] == band])

    # Department leaver and stayer totals must agree across the three attrition views
    for dept in depts:
        for suffix in (":attrition_yes", ":attrition_no"):
            sides = [
                [(v + suffix, dt) for v, dt in m[dept]] for m in (wo_by_dept, dr_by_dept, dt_by_dept)
            ]
            for a, b in ((0, 1), (0, 2), (1, 2)):
                equations.append({**{k: 1 for k in sides[a]}, **{k: -1 for k in sides[b]}})

    # Attrition identities
    for r in bundle.workforce_overview:
        dt = (str(r["department"]), str(r["job_level"]), str(r["gender"]), str(r["age_band"]))
        equations.append({("vw_workforce_overview", dt): 1, ("vw_workforce_overview:attrition_yes", dt): -1, ("vw_workforce_overview:attrition_no", dt): -1})
    for r in bundle.attrition_by_role:
        dt = (str(r["department"]), str(r["job_role"]))
        equations.append({("vw_attrition_by_role", dt): 1, ("vw_attrition_by_role:attrition_yes", dt): -1, ("vw_attrition_by_role:attrition_no", dt): -1})
    for r in bundle.attrition_by_tenure:
        dt = (str(r["department"]), str(r["tenure_band"]))
        equations.append({("vw_attrition_by_tenure", dt): 1, ("vw_attrition_by_tenure:attrition_yes", dt): -1, ("vw_attrition_by_tenure:attrition_no", dt): -1})

    return equations
