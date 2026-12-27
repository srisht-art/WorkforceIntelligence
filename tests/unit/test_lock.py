"""Unit tests for M04 lock module (mocked SQLAlchemy engine)."""

from unittest.mock import MagicMock
import pytest

from workforce_intelligence.db.lock import (
    LeaseExpiredOrLostError,
    LockBusyError,
    acquire_lock,
    locked_write_transaction,
    release_lock,
    renew_lock,
)


def _mock_engine(row=None, rowcount=1):
    conn = MagicMock()
    res = MagicMock()
    res.fetchone.return_value = row
    res.rowcount = rowcount
    conn.execute.return_value = res
    engine = MagicMock()
    engine.begin.return_value.__enter__.return_value = conn
    return engine


def test_acquire_lock_busy_raises():
    with pytest.raises(LockBusyError):
        acquire_lock(_mock_engine(row=None), "worker-1", "INGEST")


def test_renew_lock_expired_raises():
    with pytest.raises(LeaseExpiredOrLostError):
        renew_lock(_mock_engine(rowcount=0), "worker-1")


def test_release_lock_lost_ownership_raises():
    with pytest.raises(LeaseExpiredOrLostError):
        release_lock(_mock_engine(rowcount=0), "worker-1")


def test_locked_write_transaction_aborts_on_missing_lease():
    with pytest.raises(LeaseExpiredOrLostError):
        with locked_write_transaction(_mock_engine(row=None), "worker-1"):
            pass
