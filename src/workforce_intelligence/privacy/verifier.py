"""P2-3: Fail-closed privacy verifier (T-PRIV-01 through T-PRIV-07)."""

from workforce_intelligence.privacy.suppression import Cell


class PrivacyVerificationError(RuntimeError):
    """Raised when disclosure safety cannot be established (fail-closed)."""


def verify_no_small_cells_exposed(
    cells: list[Cell],
    suppressed: set[tuple[str, tuple[str, ...]]],
    threshold: int = 10,
) -> None:
    for c in cells:
        if 0 < c.count < threshold and (c.view_name, c.dimension_tuple) not in suppressed:
            raise PrivacyVerificationError(f"T-PRIV-01/06 FAIL: Exposed small cell {c}")


def verify_no_single_cell_subtraction(
    equations: list[list[tuple[str, tuple[str, ...]]]],
    suppressed: set[tuple[str, tuple[str, ...]]],
) -> None:
    for eq in equations:
        if sum(1 for k in eq if k in suppressed) == 1:
            raise PrivacyVerificationError(f"T-PRIV-02/03/04 FAIL: Single suppressed cell in equation {eq}")


def verify_cohort_differencing(
    prior_counts: dict[tuple[str, ...], int],
    new_counts: dict[tuple[str, ...], int],
    prior_attrition_yes: dict[tuple[str, ...], int],
    new_attrition_yes: dict[tuple[str, ...], int],
) -> None:
    """T-PRIV-07: Fail closed if differencing isolates a 1-person sensitive attribute."""
    for key, new_n in new_counts.items():
        old_n = prior_counts.get(key, 0)
        if abs(new_n - old_n) == 1:
            old_y = prior_attrition_yes.get(key, 0)
            new_y = new_attrition_yes.get(key, 0)
            if abs(new_y - old_y) == 1:
                raise PrivacyVerificationError(
                    f"T-PRIV-07 FAIL: Cohort differencing exposes 1-person Attrition at {key}"
                )


def verify_cohort_differencing_general(
    prior_counts: dict[tuple[str, ...], int | None],
    new_counts: dict[tuple[str, ...], int | None],
    prior_attrition_yes: dict[tuple[str, ...], int | None],
    new_attrition_yes: dict[tuple[str, ...], int | None],
    threshold: int = 10,
) -> None:
    """T-PRIV-07: Fail closed on small deltas or unsafe suppressed/missing cohort transitions."""
    for key in set(prior_counts) | set(new_counts):
        if key not in prior_counts:
            new_n = new_counts[key]
            if new_n is not None and 0 < new_n < threshold:
                raise PrivacyVerificationError(f"T-PRIV-07 FAIL: New cohort {key} has small count {new_n}")
            continue
        if key not in new_counts:
            old_n = prior_counts[key]
            if old_n is not None and 0 < old_n < threshold:
                raise PrivacyVerificationError(f"T-PRIV-07 FAIL: Disappeared cohort {key} had small count {old_n}")
            continue

        old_n = prior_counts[key]
        new_n = new_counts[key]
        if old_n is None or new_n is None:
            if old_n is None and new_n is not None and new_n < threshold:
                raise PrivacyVerificationError(f"T-PRIV-07 FAIL: Suppressed->visible small count at {key}")
            continue
        dn = abs(new_n - old_n)
        if 0 < dn < threshold:
            raise PrivacyVerificationError(f"T-PRIV-07 FAIL: Cohort headcount delta {dn} < {threshold} at {key}")

        old_y = prior_attrition_yes.get(key)
        new_y = new_attrition_yes.get(key)
        if old_y is None or new_y is None:
            continue
        dy = abs(new_y - old_y)
        if 0 < dy < threshold:
            raise PrivacyVerificationError(f"T-PRIV-07 FAIL: Cohort attrition delta {dy} < {threshold} at {key}")


def verify_transformed_bundle(
    bundle: object,
    equations: list[dict[tuple[str, tuple[str, ...]], int]] | None = None,
) -> None:
    """Verify final transformed AggregateBundle: no small cells, no leaked dependent measures, and RREF safety."""
    from workforce_intelligence.privacy.suppression import find_uniquely_reconstructible_vars
    from workforce_intelligence.publication.aggregator import AggregateBundle

    assert isinstance(bundle, AggregateBundle)
    for r in bundle.workforce_overview:
        hc, yes, no, pct = r["headcount"], r["attrition_yes_count"], r["attrition_no_count"], r["attrition_share_pct"]
        if hc is not None and 0 < int(hc) < 10:
            raise PrivacyVerificationError(f"Exposed small WO headcount: {r}")
        if hc is None and any(v is not None for v in (yes, no, pct)):
            raise PrivacyVerificationError(f"Leaked WO dependent measure on suppressed row: {r}")
        if (yes is not None and 0 < int(yes) < 10) or (no is not None and 0 < int(no) < 10):
            raise PrivacyVerificationError(f"Exposed small WO attrition count: {r}")
        if (yes is None or no is None) and pct is not None:
            raise PrivacyVerificationError(f"Leaked WO attrition_share_pct: {r}")

    for r in bundle.attrition_by_role + bundle.attrition_by_tenure:
        hc, yes, no, pct = r["headcount"], r["attrition_yes_count"], r["attrition_no_count"], r["attrition_share_pct"]
        if hc is not None and 0 < int(hc) < 10:
            raise PrivacyVerificationError(f"Exposed small attrition headcount: {r}")
        if hc is None and any(v is not None for v in (yes, no, pct)):
            raise PrivacyVerificationError(f"Leaked attrition dependent measure on suppressed row: {r}")
        if (yes is not None and 0 < int(yes) < 10) or (no is not None and 0 < int(no) < 10):
            raise PrivacyVerificationError(f"Exposed small attrition count: {r}")
        if (yes is None or no is None) and pct is not None:
            raise PrivacyVerificationError(f"Leaked attrition_share_pct: {r}")

    for r in bundle.compensation_performance:
        cnt = r["eligible_employee_count"]
        deps = (r["sum_monthly_income"], r["mean_monthly_income"], r["median_monthly_income"])
        if cnt is not None and 0 < int(cnt) < 10:
            raise PrivacyVerificationError(f"Exposed small CP eligible_employee_count: {r}")
        if cnt is None and any(v is not None for v in deps):
            raise PrivacyVerificationError(f"Leaked CP compensation measure on suppressed row: {r}")

    for r in bundle.tenure_career_development:
        hc = r["headcount"]
        deps = (r["sum_years_at_company"], r["mean_years_at_company"], r["sum_years_since_last_promotion"], r["mean_years_since_last_promotion"])
        if hc is not None and 0 < int(hc) < 10:
            raise PrivacyVerificationError(f"Exposed small TC headcount: {r}")
        if hc is None and any(v is not None for v in deps):
            raise PrivacyVerificationError(f"Leaked TC tenure measure on suppressed row: {r}")

    if equations:
        sup_keys: set[tuple[str, tuple[str, ...]]] = set()
        for r in bundle.workforce_overview:
            dt = (str(r["department"]), str(r["job_level"]), str(r["gender"]), str(r["age_band"]))
            if r["headcount"] is None:
                sup_keys.add(("vw_workforce_overview", dt))
            if r["attrition_yes_count"] is None:
                sup_keys.add(("vw_workforce_overview:attrition_yes", dt))
            if r["attrition_no_count"] is None:
                sup_keys.add(("vw_workforce_overview:attrition_no", dt))
        for r in bundle.attrition_by_role:
            dt = (str(r["department"]), str(r["job_role"]))
            if r["headcount"] is None:
                sup_keys.add(("vw_attrition_by_role", dt))
            if r["attrition_yes_count"] is None:
                sup_keys.add(("vw_attrition_by_role:attrition_yes", dt))
            if r["attrition_no_count"] is None:
                sup_keys.add(("vw_attrition_by_role:attrition_no", dt))
        for r in bundle.attrition_by_tenure:
            dt = (str(r["department"]), str(r["tenure_band"]))
            if r["headcount"] is None:
                sup_keys.add(("vw_attrition_by_tenure", dt))
            if r["attrition_yes_count"] is None:
                sup_keys.add(("vw_attrition_by_tenure:attrition_yes", dt))
            if r["attrition_no_count"] is None:
                sup_keys.add(("vw_attrition_by_tenure:attrition_no", dt))
        for r in bundle.compensation_performance:
            if r["eligible_employee_count"] is None:
                sup_keys.add(("vw_compensation_performance", (str(r["department"]), str(r["job_role"]), str(r["performance_rating"]))))
        for r in bundle.tenure_career_development:
            if r["headcount"] is None:
                sup_keys.add(("vw_tenure_career_development", (str(r["department"]), str(r["job_role"]), str(r["tenure_band"]))))
        recon = find_uniquely_reconstructible_vars(equations, sup_keys)
        if recon:
            raise PrivacyVerificationError(f"Transformed bundle still uniquely reconstructs {sorted(recon)}")
