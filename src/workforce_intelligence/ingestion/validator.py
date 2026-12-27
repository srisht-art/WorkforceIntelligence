"""CSV file, SHA-256 checksum, and schema validation."""

import hashlib
from pathlib import Path
import pandas as pd


REQUIRED_COLUMNS = {
    "EmployeeNumber", "Department", "JobLevel", "Gender", "Age",
    "JobRole", "Attrition", "MonthlyIncome", "PerformanceRating",
    "YearsAtCompany", "YearsSinceLastPromotion",
}


def compute_sha256(file_path: Path) -> str:
    h = hashlib.sha256()
    with file_path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def validate_csv(file_path: Path) -> tuple[pd.DataFrame, str]:
    if not file_path.exists() or not file_path.is_file():
        raise FileNotFoundError(f"CSV not found: {file_path}")
    checksum = compute_sha256(file_path)
    df = pd.read_csv(file_path)
    missing = REQUIRED_COLUMNS - set(df.columns)
    if missing:
        raise ValueError(f"Missing required columns: {sorted(missing)}")
    if df.empty:
        raise ValueError("Header-only CSV is not permitted (PRD §6.4).")
    return df, checksum
