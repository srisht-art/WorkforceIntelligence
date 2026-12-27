"""P2-2: Duplicate and conflict classifier (PRD §6.3, M03, DB-11)."""

from dataclasses import dataclass
from typing import Any

from workforce_intelligence.processing.transformer import (
    build_canonical_payload,
    compute_canonical_business_hash,
)


@dataclass(frozen=True)
class SourceRow:
    source_record_id: int
    source_row_number: int
    employee_number: str | None
    raw_payload: dict[str, Any]


@dataclass(frozen=True)
class ClassifiedOutcome:
    source_record_id: int
    source_row_number: int
    employee_number: str | None
    classification: str  # ACCEPTED, ACCEPTED_WITH_WARNING, DUPLICATE_IDENTICAL, QUARANTINED
    is_conflicting: bool | None
    warning_flags: dict[str, Any] | None
    quarantine_reason: str | None
    transformed_payload: dict[str, Any] | None
    canonical_business_hash: str | None


def classify_batch_records(rows: list[SourceRow]) -> list[ClassifiedOutcome]:
    """Classify source rows deterministically by source_row_number per PRD §6.3."""
    ordered = sorted(rows, key=lambda r: r.source_row_number)

    # First pass: validate EmployeeNumber and transform business fields
    prepared: list[tuple[SourceRow, dict[str, Any] | None, str | None, str | None]] = []
    by_emp: dict[str, list[int]] = {}

    for idx, row in enumerate(ordered):
        emp = None if row.employee_number is None else row.employee_number.strip()
        if not emp:
            prepared.append((row, None, None, "MISSING_EMPLOYEE_NUMBER"))
            continue
        try:
            payload = build_canonical_payload(row.raw_payload)
            bhash = compute_canonical_business_hash(payload)
            prepared.append((row, payload, bhash, None))
            by_emp.setdefault(emp, []).append(idx)
        except ValueError as exc:
            prepared.append((row, None, None, f"VALIDATION_ERROR: {exc}"))
            by_emp.setdefault(emp, []).append(idx)

    # Second pass: assign mutually exclusive classifications
    outcomes: list[ClassifiedOutcome] = []
    emp_seen_first: set[str] = set()

    for idx, (row, payload, bhash, err) in enumerate(prepared):
        if err is not None and (row.employee_number is None or not row.employee_number.strip()):
            outcomes.append(
                ClassifiedOutcome(
                    source_record_id=row.source_record_id,
                    source_row_number=row.source_row_number,
                    employee_number=None,
                    classification="QUARANTINED",
                    is_conflicting=None,
                    warning_flags=None,
                    quarantine_reason=err,
                    transformed_payload=None,
                    canonical_business_hash=None,
                )
            )
            continue

        emp = row.employee_number.strip()  # type: ignore[union-attr]
        group_indices = by_emp[emp]

        if len(group_indices) == 1:
            if err is not None:
                outcomes.append(
                    ClassifiedOutcome(
                        row.source_record_id, row.source_row_number, emp,
                        "QUARANTINED", None, None, err, None, None,
                    )
                )
            else:
                outcomes.append(
                    ClassifiedOutcome(
                        row.source_record_id, row.source_row_number, emp,
                        "ACCEPTED", None, None, None, payload, bhash,
                    )
                )
            continue

        # Multi-record group sharing EmployeeNumber
        hashes = {prepared[i][2] for i in group_indices}
        has_error = any(prepared[i][3] is not None for i in group_indices)
        is_conflicting = has_error or len(hashes) > 1

        if is_conflicting:
            outcomes.append(
                ClassifiedOutcome(
                    row.source_record_id, row.source_row_number, emp,
                    "QUARANTINED", True, None, err or "CONFLICTING_DUPLICATE_GROUP", None, None,
                )
            )
        elif emp not in emp_seen_first:
            emp_seen_first.add(emp)
            outcomes.append(
                ClassifiedOutcome(
                    row.source_record_id, row.source_row_number, emp,
                    "ACCEPTED_WITH_WARNING", False, {"duplicate_identical": True}, None, payload, bhash,
                )
            )
        else:
            outcomes.append(
                ClassifiedOutcome(
                    row.source_record_id, row.source_row_number, emp,
                    "DUPLICATE_IDENTICAL", False, None, None, payload, bhash,
                )
            )

    return outcomes
