"""Unit tests for P2-5 uncertain-COMMIT reconciliation and lease-expiry guard."""

from unittest.mock import MagicMock
import pytest

from workforce_intelligence.db.lock import LeaseExpiredOrLostError, locked_write_transaction
from workforce_intelligence.publication.recovery import reconcile_uncertain_publication


def _mock_conn(snap_row=None, ptr_row=None):
    conn = MagicMock()
    r1 = MagicMock(); r1.fetchone.return_value = snap_row
    r2 = MagicMock(); r2.fetchone.return_value = ptr_row
    conn.execute.side_effect = [r1, r2] if snap_row is not None else [r1]
    engine = MagicMock()
    engine.connect.return_value.__enter__.return_value = conn
    return engine


def test_reconcile_uncertain_commit_rolled_back():
    res = reconcile_uncertain_publication(_mock_conn(snap_row=None), job_id=10)
    assert res.outcome == "ROLLED_BACK" and res.snapshot_id is None


def test_reconcile_uncertain_commit_committed():
    res = reconcile_uncertain_publication(_mock_conn(snap_row=(42, True), ptr_row=(42,)), job_id=10)
    assert res.outcome == "COMMITTED" and res.snapshot_id == 42


def test_reconcile_uncertain_commit_ineligible_escalates():
    res = reconcile_uncertain_publication(_mock_conn(snap_row=(42, False)), job_id=10)
    assert res.outcome == "ESCALATE" and res.snapshot_id == 42


def test_reconcile_uncertain_commit_pointer_mismatch_escalates():
    res = reconcile_uncertain_publication(_mock_conn(snap_row=(42, True), ptr_row=(99,)), job_id=10)
    assert res.outcome == "ESCALATE" and res.snapshot_id == 42


def test_lease_expiry_aborts_locked_write_transaction():
    conn = MagicMock()
    res = MagicMock(); res.fetchone.return_value = None
    conn.execute.return_value = res
    engine = MagicMock()
    engine.begin.return_value.__enter__.return_value = conn
    with pytest.raises(LeaseExpiredOrLostError):
        with locked_write_transaction(engine, "expired-worker"):
            pass
