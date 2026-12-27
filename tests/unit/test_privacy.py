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
