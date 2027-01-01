"""P2-6 Stage 1: Power BI refresh-control handoff (wi_pub.refresh_control)."""

from dataclasses import dataclass
from typing import Literal, Protocol

from sqlalchemy import text
from sqlalchemy.engine import Engine
from sqlalchemy.exc import IntegrityError

TerminalRefreshStatus = Literal["SUCCEEDED", "FAILED", "ABANDONED"]


class RefreshInProgressError(RuntimeError):
    """Raised when an IN_PROGRESS refresh already exists for semantic_model_id."""


class RefreshClient(Protocol):
    """Protocol for triggering an external semantic-model refresh."""

    def trigger_refresh(self, semantic_model_id: str, snapshot_id: int) -> str | None:
        """Trigger refresh and return pbi_refresh_request_id, or None if unknown/unavailable."""
        ...


class StubRefreshClient:
    """Explicitly stubbed RefreshClient for local/test use; never contacts Power BI."""

    def __init__(self, request_id: str | None = "stub-refresh-request-001") -> None:
        self.request_id = request_id
        self.calls: list[tuple[str, int]] = []

    def trigger_refresh(self, semantic_model_id: str, snapshot_id: int) -> str | None:
        self.calls.append((semantic_model_id, snapshot_id))
        return self.request_id


@dataclass(frozen=True)
class RefreshHandoffResult:
    refresh_id: int
    refresh_status: str  # IN_PROGRESS, SUCCEEDED, FAILED, ABANDONED
    pbi_refresh_request_id: str | None


def start_refresh(engine: Engine, semantic_model_id: str, snapshot_id: int) -> int:
    """Insert a new IN_PROGRESS row in wi_pub.refresh_control before external refresh."""
    if not semantic_model_id or not semantic_model_id.strip():
        raise ValueError("semantic_model_id must be non-empty")
    try:
        with engine.begin() as conn:
            refresh_id = conn.execute(
                text("""
                    INSERT INTO wi_pub.refresh_control (semantic_model_id, snapshot_id, refresh_status)
                    VALUES (:model_id, :sid, 'IN_PROGRESS')
                    RETURNING refresh_id
                """),
                {"model_id": semantic_model_id, "sid": snapshot_id},
            ).scalar_one()
    except IntegrityError as exc:
        if "uq_refresh_one_in_progress_per_model" in str(exc):
            raise RefreshInProgressError(
                f"A refresh is already IN_PROGRESS for semantic_model_id={semantic_model_id!r}"
            ) from exc
        raise
    return int(refresh_id)


def record_refresh_request_id(engine: Engine, refresh_id: int, pbi_refresh_request_id: str) -> None:
    """Record the one-time pbi_refresh_request_id while refresh_status is IN_PROGRESS."""
    if not pbi_refresh_request_id or not pbi_refresh_request_id.strip():
        raise ValueError("pbi_refresh_request_id must be non-empty")
    with engine.begin() as conn:
        res = conn.execute(
            text("""
                UPDATE wi_pub.refresh_control
                SET pbi_refresh_request_id = :req_id
                WHERE refresh_id = :rid
                  AND refresh_status = 'IN_PROGRESS'
                  AND pbi_refresh_request_id IS NULL
            """),
            {"rid": refresh_id, "req_id": pbi_refresh_request_id},
        )
        if res.rowcount != 1:
            raise RuntimeError(f"Cannot record request_id for refresh_id={refresh_id}")


def complete_refresh(
    engine: Engine,
    refresh_id: int,
    status: TerminalRefreshStatus,
    *,
    abandoned_reason: str | None = None,
) -> None:
    """Transition an IN_PROGRESS refresh to a terminal status (SUCCEEDED, FAILED, ABANDONED)."""
    if status not in ("SUCCEEDED", "FAILED", "ABANDONED"):
        raise ValueError(f"Invalid terminal refresh_status: {status!r}")
    if status == "ABANDONED" and (not abandoned_reason or not abandoned_reason.strip()):
        raise ValueError("abandoned_reason is required when status='ABANDONED'")
    if status != "ABANDONED" and abandoned_reason is not None:
        raise ValueError("abandoned_reason must be None unless status='ABANDONED'")

    with engine.begin() as conn:
        res = conn.execute(
            text("""
                UPDATE wi_pub.refresh_control
                SET refresh_status = :status,
                    completed_at = clock_timestamp(),
                    abandoned_reason = :reason
                WHERE refresh_id = :rid
                  AND refresh_status = 'IN_PROGRESS'
            """),
            {"rid": refresh_id, "status": status, "reason": abandoned_reason},
        )
        if res.rowcount != 1:
            raise RuntimeError(f"Cannot complete refresh_id={refresh_id} (not IN_PROGRESS)")


def execute_refresh_handoff(
    engine: Engine,
    refresh_client: RefreshClient,
    semantic_model_id: str,
    snapshot_id: int,
    *,
    confirmed_outcome: Literal["SUCCEEDED", "FAILED"] | None = None,
) -> RefreshHandoffResult:
    """Insert IN_PROGRESS first, trigger refresh, record request_id, and complete only if confirmed."""
    refresh_id = start_refresh(engine, semantic_model_id, snapshot_id)
    try:
        req_id = refresh_client.trigger_refresh(semantic_model_id, snapshot_id)
    except Exception:
        if isinstance(refresh_client, StubRefreshClient):
            complete_refresh(
                engine,
                refresh_id,
                "ABANDONED",
                abandoned_reason="StubRefreshClient: no external Power BI refresh executed",
            )
            return RefreshHandoffResult(
                refresh_id=refresh_id,
                refresh_status="ABANDONED",
                pbi_refresh_request_id=None,
            )
        return RefreshHandoffResult(refresh_id=refresh_id, refresh_status="IN_PROGRESS", pbi_refresh_request_id=None)

    if req_id is not None and req_id.strip():
        record_refresh_request_id(engine, refresh_id, req_id)

    if isinstance(refresh_client, StubRefreshClient):
        complete_refresh(
            engine,
            refresh_id,
            "ABANDONED",
            abandoned_reason="StubRefreshClient: no external Power BI refresh executed",
        )
        return RefreshHandoffResult(refresh_id=refresh_id, refresh_status="ABANDONED", pbi_refresh_request_id=req_id)

    if confirmed_outcome in ("SUCCEEDED", "FAILED"):
        complete_refresh(engine, refresh_id, confirmed_outcome)
        return RefreshHandoffResult(refresh_id=refresh_id, refresh_status=confirmed_outcome, pbi_refresh_request_id=req_id)

    return RefreshHandoffResult(refresh_id=refresh_id, refresh_status="IN_PROGRESS", pbi_refresh_request_id=req_id)
