"""Unit tests for P2-3 privacy suppression and T-PRIV-01 through T-PRIV-07."""

import pytest

from workforce_intelligence.privacy.suppression import (
    Cell,
    apply_primary_and_complementary_suppression,
    suppress_income_unit,
)
from workforce_intelligence.privacy.verifier import (
    PrivacyVerificationError,
    verify_cohort_differencing,
    verify_no_single_cell_subtraction,
    verify_no_small_cells_exposed,
)


def test_t_priv_01_and_02_primary_and_complementary():
    cells = [
        Cell("vw_workforce_overview", ("HR", "A1"), 18),
        Cell("vw_workforce_overview", ("HR", "A2"), 7),
    ]
    eqs = [[("vw_workforce_overview", ("HR", "A1")), ("vw_workforce_overview", ("HR", "A2"))]]
    sup = apply_primary_and_complementary_suppression(cells, eqs)
    assert ("vw_workforce_overview", ("HR", "A2")) in sup
    assert ("vw_workforce_overview", ("HR", "A1")) in sup
    verify_no_small_cells_exposed(cells, sup)
    verify_no_single_cell_subtraction(eqs, sup)


def test_t_priv_05_income_unit_and_null_preservation():
    assert suppress_income_unit(8, "5000.00", "5000.00") == (None, None, None)
    assert suppress_income_unit(12, "6000.00", "5900.00", is_complementary_suppressed=True) == (None, None, None)
    assert suppress_income_unit(15, "6000.00", "5900.00") == (15, "6000.00", "5900.00")


def test_t_priv_07_cohort_differencing_fails_closed():
    with pytest.raises(PrivacyVerificationError, match="T-PRIV-07 FAIL"):
        verify_cohort_differencing(
            prior_counts={("HR", "L1", "A2"): 10},
            new_counts={("HR", "L1", "A2"): 11},
            prior_attrition_yes={("HR", "L1", "A2"): 2},
            new_attrition_yes={("HR", "L1", "A2"): 3},
        )


def test_t_priv_03_cross_view_reconstruction():
    cells = [
        Cell("vw_workforce_overview", ("Sales", "L1"), 12),
        Cell("vw_attrition_patterns", ("Sales", "L1", "T1"), 9),
        Cell("vw_attrition_patterns", ("Sales", "L1", "T2"), 3),
    ]
    eqs = [[("vw_attrition_patterns", ("Sales", "L1", "T1")), ("vw_attrition_patterns", ("Sales", "L1", "T2"))]]
    sup = apply_primary_and_complementary_suppression(cells, eqs)
    assert ("vw_attrition_patterns", ("Sales", "L1", "T1")) in sup
    assert ("vw_attrition_patterns", ("Sales", "L1", "T2")) in sup
    verify_no_small_cells_exposed(cells, sup)
    verify_no_single_cell_subtraction(eqs, sup)


def test_t_priv_04_repeated_slicer_differencing():
    cells = [
        Cell("vw_workforce_overview", ("Sales", "L1"), 10),
        Cell("vw_workforce_overview", ("Sales", "L2"), 6),
    ]
    eqs = [[("vw_workforce_overview", ("Sales", "L1")), ("vw_workforce_overview", ("Sales", "L2"))]]
    sup = apply_primary_and_complementary_suppression(cells, eqs)
    assert ("vw_workforce_overview", ("Sales", "L1")) in sup
    assert ("vw_workforce_overview", ("Sales", "L2")) in sup
    verify_no_single_cell_subtraction(eqs, sup)


def test_t_priv_06_null_never_zero():
    out = suppress_income_unit(7, "5000.00", "5000.00")
    assert all(v is None for v in out)
    assert 0 not in out


def test_global_rref_detects_three_equation_reconstruction_and_resolves():
    from workforce_intelligence.privacy.suppression import (
        Cell,
        apply_global_complementary_suppression,
        find_uniquely_reconstructible_vars,
    )

    k1 = ("vw", ("A", "1"))
    k2 = ("vw", ("A", "2"))
    k3 = ("vw", ("B", "1"))
    k4 = ("vw", ("B", "2"))
    cells = [Cell("vw", k1[1], 5), Cell("vw", k2[1], 15), Cell("vw", k3[1], 12), Cell("vw", k4[1], 20)]
    eqs = [{k1: 1, k2: 1}, {k2: 1, k3: 1}, {k1: 1, k3: 1, k4: 1}]

    # If k1, k2, k3 are suppressed, k1+k2 and k2+k3 and k1+k3? Here k1, k2, k3 in {k1,k2}, {k2,k3}, {k1,k3}
    tri_eqs = [{k1: 1, k2: 1}, {k2: 1, k3: 1}, {k1: 1, k3: 1}]
    recon = find_uniquely_reconstructible_vars(tri_eqs, {k1, k2, k3})
    assert recon == {k1, k2, k3}

    sup = apply_global_complementary_suppression(cells, eqs, threshold=10)
    assert find_uniquely_reconstructible_vars(eqs, sup) == set()


def test_global_suppression_fails_closed_when_no_candidate():
    from workforce_intelligence.privacy.suppression import Cell, apply_global_complementary_suppression
    from workforce_intelligence.privacy.verifier import PrivacyVerificationError

    k1 = ("vw", ("A", "1"))
    k2 = ("vw", ("A", "2"))
    cells = [Cell("vw", k1[1], 5), Cell("vw", k2[1], 0)]
    eqs = [{k1: 1, k2: 1}]
    with pytest.raises(PrivacyVerificationError, match="no complementary suppression candidate"):
        apply_global_complementary_suppression(cells, eqs, threshold=10)


def test_apply_privacy_gate_to_bundle_cross_view_and_transformed_verifier():
    from decimal import Decimal
    from workforce_intelligence.privacy.suppression import apply_privacy_gate_to_bundle
    from workforce_intelligence.publication.aggregator import AggregateBundle

    bundle = AggregateBundle(
        workforce_overview=[
            {"department": "Sales", "job_level": 1, "gender": "Female", "age_band": "A2", "headcount": 15, "attrition_yes_count": 2, "attrition_no_count": 13, "attrition_share_pct": Decimal("13.33")},
            {"department": "Sales", "job_level": 2, "gender": "Female", "age_band": "A2", "headcount": 20, "attrition_yes_count": 10, "attrition_no_count": 10, "attrition_share_pct": Decimal("50.00")},
        ],
        attrition_by_role=[
            {"department": "Sales", "job_role": "Exec", "headcount": 15, "attrition_yes_count": 2, "attrition_no_count": 13, "attrition_share_pct": Decimal("13.33")},
            {"department": "Sales", "job_role": "Mgr", "headcount": 20, "attrition_yes_count": 10, "attrition_no_count": 10, "attrition_share_pct": Decimal("50.00")},
        ],
        attrition_by_tenure=[
            {"department": "Sales", "tenure_band": "T2", "headcount": 35, "attrition_yes_count": 12, "attrition_no_count": 23, "attrition_share_pct": Decimal("34.29")},
        ],
        compensation_performance=[
            {"department": "Sales", "job_role": "Exec", "performance_rating": 3, "eligible_employee_count": 35, "sum_monthly_income": Decimal("175000.00"), "mean_monthly_income": Decimal("5000.00"), "median_monthly_income": Decimal("5000.00")},
        ],
        tenure_career_development=[
            {"department": "Sales", "job_role": "Exec", "tenure_band": "T2", "headcount": 35, "sum_years_at_company": 175, "mean_years_at_company": Decimal("5.00"), "sum_years_since_last_promotion": 35, "mean_years_since_last_promotion": Decimal("1.00")},
        ],
    )
    out = apply_privacy_gate_to_bundle(bundle)
    # Row 0 had attrition_yes_count=2 (<10), so attrition measures are None while headcount=15 remains visible
    assert out.workforce_overview[0]["headcount"] == 15
    assert out.workforce_overview[0]["attrition_yes_count"] is None
    assert out.workforce_overview[0]["attrition_no_count"] is None
    assert out.workforce_overview[0]["attrition_share_pct"] is None


def test_t_priv_07_handles_suppressed_none_without_treating_as_zero():
    from workforce_intelligence.privacy.verifier import verify_cohort_differencing_general

    # Prior suppressed (None) -> new visible (15) must not be treated as 15 - 0 = 15
    verify_cohort_differencing_general(
        {("Sales", "1", "Female", "A2"): None},
        {("Sales", "1", "Female", "A2"): 15},
        {("Sales", "1", "Female", "A2"): None},
        {("Sales", "1", "Female", "A2"): 10},
    )


def test_build_all_equations_excludes_within_view_and_cp():
    from decimal import Decimal
    from workforce_intelligence.privacy.suppression import build_all_equations
    from workforce_intelligence.publication.aggregator import AggregateBundle

    bundle = AggregateBundle(
        workforce_overview=[
            {"department": "Sales", "job_level": 1, "gender": "Female", "age_band": "A2", "headcount": 15, "attrition_yes_count": 10, "attrition_no_count": 5, "attrition_share_pct": Decimal("66.67")},
        ],
        attrition_by_role=[
            {"department": "Sales", "job_role": "Exec", "headcount": 15, "attrition_yes_count": 10, "attrition_no_count": 5, "attrition_share_pct": Decimal("66.67")},
        ],
        attrition_by_tenure=[
            {"department": "Sales", "tenure_band": "T2", "headcount": 15, "attrition_yes_count": 10, "attrition_no_count": 5, "attrition_share_pct": Decimal("66.67")},
        ],
        compensation_performance=[
            {"department": "Sales", "job_role": "Exec", "performance_rating": 3, "eligible_employee_count": 15, "sum_monthly_income": Decimal("75000.00"), "mean_monthly_income": Decimal("5000.00"), "median_monthly_income": Decimal("5000.00")},
        ],
        tenure_career_development=[
            {"department": "Sales", "job_role": "Exec", "tenure_band": "T2", "headcount": 15, "sum_years_at_company": 75, "mean_years_at_company": Decimal("5.00"), "sum_years_since_last_promotion": 15, "mean_years_since_last_promotion": Decimal("1.00")},
        ],
    )
    eqs = build_all_equations(bundle)
    assert len(eqs) >= 4
    assert any(any(k[0].endswith(":attrition_yes") for k in eq) for eq in eqs)


def test_build_all_equations_rejects_unmatched_cross_view_cohorts():
    from decimal import Decimal
    from workforce_intelligence.privacy.suppression import build_all_equations
    from workforce_intelligence.privacy.verifier import PrivacyVerificationError
    from workforce_intelligence.publication.aggregator import AggregateBundle

    bundle = AggregateBundle(
        workforce_overview=[
            {"department": "Sales", "job_level": 1, "gender": "Female", "age_band": "A2", "headcount": 15, "attrition_yes_count": 10, "attrition_no_count": 5, "attrition_share_pct": Decimal("66.67")},
        ],
        attrition_by_role=[
            {"department": "HR", "job_role": "Mgr", "headcount": 15, "attrition_yes_count": 10, "attrition_no_count": 5, "attrition_share_pct": Decimal("66.67")},
        ],
        attrition_by_tenure=[
            {"department": "HR", "tenure_band": "T2", "headcount": 15, "attrition_yes_count": 10, "attrition_no_count": 5, "attrition_share_pct": Decimal("66.67")},
        ],
        compensation_performance=[],
        tenure_career_development=[],
    )
    with pytest.raises(PrivacyVerificationError, match="Cross-view department mismatch between WO and by_role"):
        build_all_equations(bundle)


def test_build_all_equations_rejects_cross_view_total_mismatch():
    from decimal import Decimal
    from workforce_intelligence.privacy.suppression import build_all_equations
    from workforce_intelligence.privacy.verifier import PrivacyVerificationError
    from workforce_intelligence.publication.aggregator import AggregateBundle

    bundle = AggregateBundle(
        workforce_overview=[
            {"department": "Sales", "job_level": 1, "gender": "Female", "age_band": "A2", "headcount": 15, "attrition_yes_count": 10, "attrition_no_count": 5, "attrition_share_pct": Decimal("66.67")},
        ],
        attrition_by_role=[
            {"department": "Sales", "job_role": "Exec", "headcount": 20, "attrition_yes_count": 10, "attrition_no_count": 10, "attrition_share_pct": Decimal("50.00")},
        ],
        attrition_by_tenure=[
            {"department": "Sales", "tenure_band": "T2", "headcount": 20, "attrition_yes_count": 10, "attrition_no_count": 10, "attrition_share_pct": Decimal("50.00")},
        ],
        compensation_performance=[],
        tenure_career_development=[],
    )
    with pytest.raises(PrivacyVerificationError, match="Cross-view department mismatch"):
        build_all_equations(bundle)


def test_attrition_identity_reconstruction_detected_by_rref():
    from workforce_intelligence.privacy.suppression import find_uniquely_reconstructible_vars

    dt = ("Sales", "1", "Female", "A2")
    eqs = [{
        ("vw_workforce_overview:headcount", dt): 1,
        ("vw_workforce_overview:attrition_yes", dt): -1,
        ("vw_workforce_overview:attrition_no", dt): -1,
    }]
    # If only attrition_yes is suppressed, it is uniquely reconstructible from headcount - attrition_no
    recon = find_uniquely_reconstructible_vars(eqs, {("vw_workforce_overview:attrition_yes", dt)})
    assert recon == {("vw_workforce_overview:attrition_yes", dt)}
    # If both attrition_yes and attrition_no are suppressed, neither is uniquely reconstructible
    assert find_uniquely_reconstructible_vars(
        eqs,
        {("vw_workforce_overview:attrition_yes", dt), ("vw_workforce_overview:attrition_no", dt)},
    ) == set()


def test_attrition_no_small_count_cannot_be_reconstructed_from_headcount_and_yes():
    from decimal import Decimal
    from workforce_intelligence.privacy.suppression import apply_privacy_gate_to_bundle
    from workforce_intelligence.publication.aggregator import AggregateBundle

    bundle = AggregateBundle(
        workforce_overview=[
            {"department": "Sales", "job_level": 1, "gender": "Female", "age_band": "A2", "headcount": 15, "attrition_yes_count": 12, "attrition_no_count": 3, "attrition_share_pct": Decimal("80.00")},
            {"department": "Sales", "job_level": 2, "gender": "Female", "age_band": "A2", "headcount": 20, "attrition_yes_count": 10, "attrition_no_count": 10, "attrition_share_pct": Decimal("50.00")},
        ],
        attrition_by_role=[
            {"department": "Sales", "job_role": "Exec", "headcount": 15, "attrition_yes_count": 12, "attrition_no_count": 3, "attrition_share_pct": Decimal("80.00")},
            {"department": "Sales", "job_role": "Mgr", "headcount": 20, "attrition_yes_count": 10, "attrition_no_count": 10, "attrition_share_pct": Decimal("50.00")},
        ],
        attrition_by_tenure=[
            {"department": "Sales", "tenure_band": "T2", "headcount": 35, "attrition_yes_count": 22, "attrition_no_count": 13, "attrition_share_pct": Decimal("62.86")},
        ],
        compensation_performance=[
            {"department": "Sales", "job_role": "Exec", "performance_rating": 3, "eligible_employee_count": 35, "sum_monthly_income": Decimal("175000.00"), "mean_monthly_income": Decimal("5000.00"), "median_monthly_income": Decimal("5000.00")},
        ],
        tenure_career_development=[
            {"department": "Sales", "job_role": "Exec", "tenure_band": "T2", "headcount": 35, "sum_years_at_company": 175, "mean_years_at_company": Decimal("5.00"), "sum_years_since_last_promotion": 35, "mean_years_since_last_promotion": Decimal("1.00")},
        ],
    )
    out = apply_privacy_gate_to_bundle(bundle)
    assert out.workforce_overview[0]["headcount"] == 15
    assert out.workforce_overview[0]["attrition_yes_count"] is None
    assert out.workforce_overview[0]["attrition_no_count"] is None
    assert out.workforce_overview[0]["attrition_share_pct"] is None
