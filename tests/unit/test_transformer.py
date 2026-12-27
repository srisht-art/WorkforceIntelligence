"""Unit tests for P2-1 canonical transformation and hashing (WI-TDC-001 v0.2)."""

from decimal import Decimal
import pytest

from workforce_intelligence.processing.transformer import (
    build_canonical_payload,
    compute_canonical_business_hash,
    derive_age_band,
    derive_tenure_band,
)


def _sample_record() -> dict:
    return {
        "Department": "Sales",
        "JobLevel": 2,
        "Gender": "Female",
        "Age": 34,
        "JobRole": "Sales Executive",
        "Attrition": "No",
        "MonthlyIncome": Decimal("5000.005"),
        "PerformanceRating": 3,
        "YearsAtCompany": 5,
        "YearsSinceLastPromotion": 1,
    }


def test_canonical_payload_and_hash_deterministic():
    p1 = build_canonical_payload(_sample_record())
    p2 = build_canonical_payload(_sample_record())
    assert p1["MonthlyIncome"] == "5000.01"
    assert "age_band" not in p1 and "tenure_band" not in p1
    assert compute_canonical_business_hash(p1) == compute_canonical_business_hash(p2)


def test_float_and_missing_attrition_rejected():
    rec = _sample_record()
    rec["MonthlyIncome"] = 5000.0
    with pytest.raises(ValueError, match="float"):
        build_canonical_payload(rec)

    rec2 = _sample_record()
    rec2["Attrition"] = None
    with pytest.raises(ValueError):
        build_canonical_payload(rec2)


def test_negative_zero_and_bands():
    rec = _sample_record()
    rec["MonthlyIncome"] = Decimal("-0.00")
    assert build_canonical_payload(rec)["MonthlyIncome"] == "0.00"
    assert derive_age_band(18) == "A1" and derive_age_band(60) == "A5"
    assert derive_tenure_band(1) == "T1" and derive_tenure_band(11) == "T4"
