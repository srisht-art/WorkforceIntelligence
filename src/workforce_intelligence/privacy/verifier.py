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
