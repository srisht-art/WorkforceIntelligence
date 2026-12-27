"""Unit tests for P2-2 duplicate and conflict classifier (PRD §6.3)."""

from decimal import Decimal
from workforce_intelligence.processing.classifier import SourceRow, classify_batch_records


def _payload(income: str = "5000.00") -> dict:
    return {
        "Department": "Sales",
        "JobLevel": 2,
        "Gender": "Female",
        "Age": 34,
        "JobRole": "Sales Executive",
        "Attrition": "No",
        "MonthlyIncome": Decimal(income),
        "PerformanceRating": 3,
        "YearsAtCompany": 5,
        "YearsSinceLastPromotion": 1,
    }


def test_unique_and_missing_employee_number():
    rows = [
        SourceRow(1, 1, "101", _payload()),
        SourceRow(2, 2, None, _payload()),
    ]
    res = classify_batch_records(rows)
    assert res[0].classification == "ACCEPTED"
    assert res[1].classification == "QUARANTINED"
    assert res[1].quarantine_reason == "MISSING_EMPLOYEE_NUMBER"


def test_identical_duplicate_group_ordering():
    rows = [
        SourceRow(10, 2, "202", _payload()),
        SourceRow(11, 1, "202", _payload()),
        SourceRow(12, 3, "202", _payload()),
    ]
    res = classify_batch_records(rows)
    assert [r.source_row_number for r in res] == [1, 2, 3]
    assert [r.classification for r in res] == [
        "ACCEPTED_WITH_WARNING",
        "DUPLICATE_IDENTICAL",
        "DUPLICATE_IDENTICAL",
    ]


def test_conflicting_duplicate_group_all_quarantined():
    rows = [
        SourceRow(20, 1, "303", _payload("5000.00")),
        SourceRow(21, 2, "303", _payload("5000.00")),
        SourceRow(22, 3, "303", _payload("6000.00")),
    ]
    res = classify_batch_records(rows)
    assert all(r.classification == "QUARANTINED" for r in res)
    assert all(r.is_conflicting is True for r in res)
