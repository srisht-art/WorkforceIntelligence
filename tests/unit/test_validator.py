"""Unit tests for CSV validator."""

from pathlib import Path
import pytest

from workforce_intelligence.ingestion.validator import validate_csv


def test_validate_csv_missing_file(tmp_path: Path):
    with pytest.raises(FileNotFoundError):
        validate_csv(tmp_path / "missing.csv")


def test_validate_csv_header_only_rejected(tmp_path: Path):
    p = tmp_path / "empty.csv"
    p.write_text(
        "EmployeeNumber,Department,JobLevel,Gender,Age,JobRole,Attrition,MonthlyIncome,PerformanceRating,YearsAtCompany,YearsSinceLastPromotion\n",
        encoding="utf-8",
    )
    with pytest.raises(ValueError, match="Header-only"):
        validate_csv(p)
