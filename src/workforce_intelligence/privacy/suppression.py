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
