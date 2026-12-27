"""Centralized M04 processing_lock management and FOR SHARE lease-guard."""

from contextlib import contextmanager
from datetime import timedelta
import socket
import os
import uuid
from sqlalchemy import text
from sqlalchemy.engine import Engine


class LockBusyError(RuntimeError):
    """Raised when wi_audit.processing_lock is already held."""


class LeaseExpiredOrLostError(RuntimeError):
    """Raised when the worker's lease is expired, lost, or cleared."""


def make_worker_id() -> str:
    return f"{socket.gethostname()}:{os.getpid()}:{uuid.uuid4()}"


def acquire_lock(engine: Engine, actor: str, operation_type: str, ttl_seconds: int = 300) -> None:
    sql = text("""
        UPDATE wi_audit.processing_lock
        SET is_locked = TRUE,
            locked_by = :actor,
            operation_type = :op,
            locked_at = clock_timestamp(),
            expires_at = clock_timestamp() + (:ttl || ' seconds')::interval
        WHERE lock_id = 1 AND is_locked = FALSE
        RETURNING lock_id
    """)
    with engine.begin() as conn:
        row = conn.execute(sql, {"actor": actor, "op": operation_type, "ttl": str(ttl_seconds)}).fetchone()
        if row is None:
            raise LockBusyError("wi_audit.processing_lock (lock_id=1) is already held.")


def renew_lock(engine: Engine, actor: str, ttl_seconds: int = 300) -> None:
    sql = text("""
        UPDATE wi_audit.processing_lock
        SET expires_at = clock_timestamp() + (:ttl || ' seconds')::interval
        WHERE lock_id = 1
          AND is_locked = TRUE
          AND locked_by = :actor
          AND expires_at > clock_timestamp()
    """)
    with engine.begin() as conn:
        res = conn.execute(sql, {"actor": actor, "ttl": str(ttl_seconds)})
        if res.rowcount != 1:
            raise LeaseExpiredOrLostError("Cannot renew lock: lease expired or owned by another worker.")


def release_lock(engine: Engine, actor: str) -> None:
    sql = text("""
        UPDATE wi_audit.processing_lock
        SET is_locked = FALSE,
            locked_by = NULL,
            operation_type = NULL,
            locked_at = NULL,
            expires_at = NULL
        WHERE lock_id = 1
          AND is_locked = TRUE
          AND locked_by = :actor
    """)
    with engine.begin() as conn:
        res = conn.execute(sql, {"actor": actor})
        if res.rowcount != 1:
            raise LeaseExpiredOrLostError("Cannot release lock: not held by this worker.")


@contextmanager
def locked_write_transaction(engine: Engine, actor: str):
    """Enforce FOR SHARE lease verification inside every protected write transaction."""
    lease_sql = text("""
        SELECT 1 FROM wi_audit.processing_lock
        WHERE lock_id = 1
          AND is_locked = TRUE
          AND locked_by = :actor
          AND expires_at > clock_timestamp()
        FOR SHARE
    """)
    with engine.begin() as conn:
        row = conn.execute(lease_sql, {"actor": actor}).fetchone()
        if row is None:
            raise LeaseExpiredOrLostError("Protected write aborted: lease expired or not held.")
        yield conn
