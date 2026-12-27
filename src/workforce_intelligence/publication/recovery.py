"""P2-5: Fresh-connection uncertain-COMMIT reconciliation (WI-PY-001 v1.1, WI-PY-007 v0.5)."""

from dataclasses import dataclass
from sqlalchemy import text
from sqlalchemy.engine import Engine


@dataclass(frozen=True)
class ReconciliationResult:
    outcome: str  # COMMITTED, ROLLED_BACK, ESCALATE
    snapshot_id: int | None
    detail: str


def reconcile_uncertain_publication(fresh_engine: Engine, job_id: int) -> ReconciliationResult:
    """Inspect authoritative DB state on a fresh connection after an uncertain COMMIT."""
    with fresh_engine.connect() as conn:
        snap = conn.execute(
            text("SELECT snapshot_id, is_eligible_for_reporting FROM wi_pub.published_snapshot WHERE job_id = :jid"),
            {"jid": job_id},
        ).fetchone()

        if snap is None:
            return ReconciliationResult("ROLLED_BACK", None, "No published_snapshot found; safe to release lock and retry.")

        snapshot_id, is_eligible = int(snap[0]), bool(snap[1])
        if not is_eligible:
            return ReconciliationResult("ESCALATE", snapshot_id, "Snapshot exists but is_eligible_for_reporting=FALSE; hold lock.")

        ptr = conn.execute(
            text("SELECT active_snapshot_id FROM wi_pub.active_snapshot_pointer WHERE pointer_id = 1")
        ).fetchone()
        if ptr is None or int(ptr[0]) != snapshot_id:
            return ReconciliationResult("ESCALATE", snapshot_id, "Eligible snapshot does not match active_snapshot_pointer; hold lock.")

        return ReconciliationResult("COMMITTED", snapshot_id, "Publication committed and active_snapshot_pointer matches.")
