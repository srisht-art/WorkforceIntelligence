"""P2-1: Canonical transformation and SHA-256 business hashing (WI-TDC-001 v0.2)."""

from decimal import Decimal, InvalidOperation, ROUND_HALF_UP
import hashlib
import json
import math
from typing import Any
import unicodedata


CANONICAL_FIELDS = (
    "Department",
    "JobLevel",
    "Gender",
    "Age",
    "JobRole",
    "Attrition",
    "MonthlyIncome",
    "PerformanceRating",
    "YearsAtCompany",
    "YearsSinceLastPromotion",
)


def _nfc(value: Any) -> str:
    if not isinstance(value, str):
        raise ValueError(f"Expected string, got {type(value).__name__}")
    s = unicodedata.normalize("NFC", value).strip()
    if not s:
        raise ValueError("String field cannot be blank")
    return s


def _require_int(value: Any, name: str, min_val: int | None = None) -> int:
    if isinstance(value, bool) or not isinstance(value, int):
        raise ValueError(f"{name} must be an integer")
    if min_val is not None and value < min_val:
        raise ValueError(f"{name} must be >= {min_val}")
    return value


def _normalize_income(value: Any) -> str | None:
    if value is None:
        return None
    if isinstance(value, float):
        if not math.isfinite(value):
            raise ValueError("Non-finite float rejected")
        raise ValueError("Binary float input rejected; supply Decimal or string")
    try:
        d = value if isinstance(value, Decimal) else Decimal(str(value).strip())
    except (InvalidOperation, ValueError) as exc:
        raise ValueError("Invalid MonthlyIncome") from exc
    if not d.is_finite():
        raise ValueError("Non-finite MonthlyIncome rejected")
    q = d.quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
    if q == Decimal("0.00"):
        q = Decimal("0.00")
    if q < Decimal("0.00"):
        raise ValueError("MonthlyIncome must be >= 0.00")
    return f"{q:.2f}"


def derive_age_band(age: int) -> str:
    if 18 <= age <= 24:
        return "A1"
    if 25 <= age <= 34:
        return "A2"
    if 35 <= age <= 44:
        return "A3"
    if 45 <= age <= 54:
        return "A4"
    if 55 <= age <= 60:
        return "A5"
    raise ValueError(f"Age {age} out of approved OD-05 range (18-60)")


def derive_tenure_band(years: int) -> str:
    if years < 0:
        raise ValueError("YearsAtCompany must be >= 0")
    if years < 2:
        return "T1"
    if years < 6:
        return "T2"
    if years < 11:
        return "T3"
    return "T4"


def build_canonical_payload(record: dict[str, Any]) -> dict[str, Any]:
    attrition = _nfc(record.get("Attrition"))
    if attrition not in ("Yes", "No"):
        raise ValueError(f"Invalid Attrition value: {attrition!r}")

    age = _require_int(record.get("Age"), "Age")
    if not (18 <= age <= 60):
        raise ValueError(f"Age {age} out of range 18-60")

    return {
        "Department": _nfc(record.get("Department")),
        "JobLevel": _require_int(record.get("JobLevel"), "JobLevel", min_val=1),
        "Gender": _nfc(record.get("Gender")),
        "Age": age,
        "JobRole": _nfc(record.get("JobRole")),
        "Attrition": attrition,
        "MonthlyIncome": _normalize_income(record.get("MonthlyIncome")),
        "PerformanceRating": _require_int(record.get("PerformanceRating"), "PerformanceRating", min_val=1),
        "YearsAtCompany": _require_int(record.get("YearsAtCompany"), "YearsAtCompany", min_val=0),
        "YearsSinceLastPromotion": _require_int(record.get("YearsSinceLastPromotion"), "YearsSinceLastPromotion", min_val=0),
    }


def compute_canonical_business_hash(payload: dict[str, Any]) -> str:
    serialized = json.dumps(payload, sort_keys=True, ensure_ascii=False, separators=(",", ":"))
    return hashlib.sha256(serialized.encode("utf-8")).hexdigest()
