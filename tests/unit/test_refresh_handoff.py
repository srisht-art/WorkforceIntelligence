"""Unit tests for P2-6 Stage 1: refresh_handoff."""

from unittest.mock import MagicMock

import pytest

from workforce_intelligence.orchestration.refresh_handoff import (
    StubRefreshClient,
    complete_refresh,
    execute_refresh_handoff,
    record_refresh_request_id,
    start_refresh,
)


def _mock_engine(scalar_return=None, rowcount=1):
    conn = MagicMock()
    res = MagicMock()
    res.scalar_one.return_value = scalar_return
    res.rowcount = rowcount
    conn.execute.return_value = res
    engine = MagicMock()
    engine.begin.return_value.__enter__.return_value = conn
    engine.begin.return_value.__exit__.return_value = False
    return engine, conn


def test_start_refresh_inserts_in_progress():
    engine, conn = _mock_engine(scalar_return=42)
    rid = start_refresh(engine, "model-1", 10)
    assert rid == 42
    sql_text = str(conn.execute.call_args[0][0])
    assert "IN_PROGRESS" in sql_text


def test_record_refresh_request_id_updates_once():
    engine, _ = _mock_engine(rowcount=1)
    record_refresh_request_id(engine, 42, "pbi-req-99")

    engine_fail, _ = _mock_engine(rowcount=0)
    with pytest.raises(RuntimeError, match="Cannot record request_id"):
        record_refresh_request_id(engine_fail, 42, "pbi-req-99")


def test_complete_refresh_validates_statuses_and_abandoned_reason():
    engine, _ = _mock_engine(rowcount=1)
    complete_refresh(engine, 42, "SUCCEEDED")
    complete_refresh(engine, 42, "FAILED")
    complete_refresh(engine, 42, "ABANDONED", abandoned_reason="Operator verified stopped")

    with pytest.raises(ValueError, match="abandoned_reason is required"):
        complete_refresh(engine, 42, "ABANDONED")

    with pytest.raises(ValueError, match="Invalid terminal refresh_status"):
        complete_refresh(engine, 42, "RECONCILIATION_HOLD")  # type: ignore[arg-type]


def test_execute_refresh_handoff_inserts_before_trigger_and_keeps_unknown_in_progress():
    engine, conn = _mock_engine(scalar_return=7, rowcount=1)
    events: list[str] = []
    orig_execute = conn.execute

    def _track_execute(*args, **kwargs):
        events.append("db_insert_or_update")
        return orig_execute(*args, **kwargs)

    conn.execute = _track_execute

    class _TrackingStub(StubRefreshClient):
        def trigger_refresh(self, semantic_model_id: str, snapshot_id: int) -> str | None:
            events.append("trigger_refresh")
            return super().trigger_refresh(semantic_model_id, snapshot_id)

    client = _TrackingStub(request_id="stub-req-1")
    res = execute_refresh_handoff(engine, client, "model-1", 10, confirmed_outcome=None)
    assert events[0] == "db_insert_or_update"
    assert events[1] == "trigger_refresh"
    assert res.refresh_id == 7
    assert res.refresh_status == "IN_PROGRESS"
    assert res.pbi_refresh_request_id == "stub-req-1"


def test_execute_refresh_handoff_keeps_in_progress_on_trigger_exception():
    engine, _ = _mock_engine(scalar_return=8, rowcount=1)

    class _FailingClient:
        def trigger_refresh(self, semantic_model_id: str, snapshot_id: int) -> str | None:
            raise TimeoutError("Power BI API timeout")

    res = execute_refresh_handoff(engine, _FailingClient(), "model-1", 10, confirmed_outcome="SUCCEEDED")
    assert res.refresh_id == 8
    assert res.refresh_status == "IN_PROGRESS"
    assert res.pbi_refresh_request_id is None
