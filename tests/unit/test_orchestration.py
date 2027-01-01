"""Unit tests for P2-6 Stage 2: pipeline orchestration."""

from contextlib import contextmanager
from pathlib import Path
from unittest.mock import MagicMock, patch

import pytest

from workforce_intelligence.db.lock import LeaseExpiredOrLostError
from workforce_intelligence.orchestration.pipeline import (
    EscalationRequiredError,
    UncertainCommitError,
    run_pipeline,
)
from workforce_intelligence.orchestration.refresh_handoff import StubRefreshClient
from workforce_intelligence.publication.recovery import ReconciliationResult


def _write_sample_csv(tmp_path: Path) -> Path:
    p = tmp_path / "sample.csv"
    p.write_text(
        "EmployeeNumber,Department,JobLevel,Gender,Age,JobRole,Attrition,MonthlyIncome,PerformanceRating,YearsAtCompany,YearsSinceLastPromotion\n"
        "1001,Sales,2,Female,34,Sales Executive,Yes,5000.00,3,5,1\n"
        "1002,Sales,2,Female,34,Sales Executive,No,7000.00,3,5,1\n",
        encoding="utf-8",
    )
    return p


def _mock_engine_for_pipeline(existing_row=None, job_id=101):
    conn = MagicMock()
    res = MagicMock()
    res.fetchone.return_value = existing_row
    res.scalar_one.return_value = job_id
    res.rowcount = 1
    conn.execute.return_value = res
    engine = MagicMock()
    engine.connect.return_value.__enter__.return_value = conn
    engine.connect.return_value.__exit__.return_value = False
    engine.begin.return_value.__enter__.return_value = conn
    engine.begin.return_value.__exit__.return_value = False
    return engine


def test_run_pipeline_skips_idempotent_success(tmp_path: Path):
    csv_path = _write_sample_csv(tmp_path)
    engine = _mock_engine_for_pipeline(existing_row=(10, 20), job_id=101)
    pub_eng = _mock_engine_for_pipeline(existing_row=(30,), job_id=101)
    res = run_pipeline(
        engine,
        lambda: pub_eng,
        csv_path,
        "worker-1",
        semantic_model_id="model-1",
        refresh_client=StubRefreshClient(),
        pub_engine=pub_eng,
    )
    assert res.processing_status == "SKIPPED_IDEMPOTENT"
    assert res.publication_status == "SKIPPED_IDEMPOTENT"
    assert res.snapshot_id == 30
    assert res.refresh_status == "NOT_RUN"


@contextmanager
def _fake_locked_tx(engine, actor, *_args):
    with engine.begin() as conn:
        yield conn


@patch("workforce_intelligence.orchestration.pipeline.locked_write_transaction", new=_fake_locked_tx)
@patch("workforce_intelligence.orchestration.pipeline.release_lock")
@patch("workforce_intelligence.orchestration.pipeline.acquire_lock")
@patch("workforce_intelligence.orchestration.pipeline.publish_snapshot", return_value=55)
@patch("workforce_intelligence.orchestration.pipeline._apply_privacy_gate", side_effect=lambda b, *_args: (b, "BASELINE_FIRST_SNAPSHOT"))
@patch("workforce_intelligence.orchestration.pipeline.build_aggregates")
@patch("workforce_intelligence.orchestration.pipeline.load_ingestion_batch", return_value=20)
def test_run_pipeline_happy_path_and_forced_rerun(
    mock_load, mock_agg, mock_verify, mock_pub, mock_acq, mock_rel, tmp_path: Path
):
    csv_path = _write_sample_csv(tmp_path)
    engine = _mock_engine_for_pipeline(existing_row=None, job_id=101)
    client = StubRefreshClient(request_id="stub-1")
    res = run_pipeline(
        engine,
        lambda: engine,
        csv_path,
        "worker-1",
        semantic_model_id="model-1",
        refresh_client=client,
        force_rerun=True,
        confirmed_refresh_outcome="SUCCEEDED",
    )
    assert res.processing_status == "SUCCESS"
    assert res.publication_status == "COMMITTED"
    assert res.snapshot_id == 55
    assert res.refresh_status == "ABANDONED"
    assert [c.args[2] for c in mock_acq.call_args_list] == ["INGEST", "PROCESS", "PUBLISH"]
    assert mock_rel.call_count == 3


@contextmanager
def _fake_locked_tx(engine, actor, *_args):
    with engine.begin() as conn:
        yield conn


@patch("workforce_intelligence.orchestration.pipeline.locked_write_transaction", new=_fake_locked_tx)
@patch("workforce_intelligence.orchestration.pipeline.release_lock")
@patch("workforce_intelligence.orchestration.pipeline.acquire_lock")
@patch("workforce_intelligence.orchestration.pipeline.publish_snapshot")
@patch("workforce_intelligence.orchestration.pipeline._apply_privacy_gate", side_effect=lambda b, *_args: (b, "BASELINE_FIRST_SNAPSHOT"))
@patch("workforce_intelligence.orchestration.pipeline.build_aggregates")
@patch("workforce_intelligence.orchestration.pipeline.load_ingestion_batch", return_value=20)
def test_run_pipeline_skips_release_on_lease_expired(
    mock_load, mock_agg, mock_verify, mock_pub, mock_acq, mock_rel, tmp_path: Path
):
    mock_pub.side_effect = LeaseExpiredOrLostError("expired")
    csv_path = _write_sample_csv(tmp_path)
    engine = _mock_engine_for_pipeline(existing_row=None, job_id=101)
    with pytest.raises(LeaseExpiredOrLostError):
        run_pipeline(
            engine,
            lambda: engine,
            csv_path,
            "worker-1",
            semantic_model_id="model-1",
            refresh_client=StubRefreshClient(),
        )
    assert mock_rel.call_count == 3


@patch("workforce_intelligence.orchestration.pipeline.reconcile_uncertain_publication")
@contextmanager
def _fake_locked_tx(engine, actor, *_args):
    with engine.begin() as conn:
        yield conn


@patch("workforce_intelligence.orchestration.pipeline.reconcile_uncertain_publication")
@patch("workforce_intelligence.orchestration.pipeline.locked_write_transaction", new=_fake_locked_tx)
@patch("workforce_intelligence.orchestration.pipeline.release_lock")
@patch("workforce_intelligence.orchestration.pipeline.acquire_lock")
@patch("workforce_intelligence.orchestration.pipeline.publish_snapshot")
@patch("workforce_intelligence.orchestration.pipeline._apply_privacy_gate", side_effect=lambda b, *_args: (b, "BASELINE_FIRST_SNAPSHOT"))
@patch("workforce_intelligence.orchestration.pipeline.build_aggregates")
@patch("workforce_intelligence.orchestration.pipeline.load_ingestion_batch", return_value=20)
def test_run_pipeline_escalate_halts_and_preserves_lock(
    mock_load, mock_agg, mock_verify, mock_pub, mock_acq, mock_rel, mock_rec, tmp_path: Path
):
    mock_pub.side_effect = UncertainCommitError(101, RuntimeError("lost ack"))
    mock_rec.return_value = ReconciliationResult("ESCALATE", 55, "pointer mismatch")
    csv_path = _write_sample_csv(tmp_path)
    engine = _mock_engine_for_pipeline(existing_row=None, job_id=101)
    fresh = MagicMock()
    with pytest.raises(EscalationRequiredError, match="pointer mismatch"):
        run_pipeline(
            engine,
            lambda: fresh,
            csv_path,
            "worker-1",
            semantic_model_id="model-1",
            refresh_client=StubRefreshClient(),
        )
    assert mock_rel.call_count == 3
    fresh.dispose.assert_called_once()


def test_run_pipeline_rejects_invalid_git_commit_hash_before_db(tmp_path: Path):
    csv_path = _write_sample_csv(tmp_path)
    engine = _mock_engine_for_pipeline(existing_row=None, job_id=101)
    with pytest.raises(ValueError, match="Invalid git_commit_hash"):
        run_pipeline(
            engine,
            lambda: engine,
            csv_path,
            "worker-1",
            semantic_model_id="model-1",
            refresh_client=StubRefreshClient(),
            git_commit_hash="local",
        )
    engine.connect.assert_not_called()
    engine.begin.assert_not_called()


@patch("workforce_intelligence.orchestration.pipeline.execute_refresh_handoff")
@contextmanager
def _fake_locked_tx(engine, actor, *_args):
    with engine.begin() as conn:
        yield conn


@patch("workforce_intelligence.orchestration.pipeline.execute_refresh_handoff")
@patch("workforce_intelligence.orchestration.pipeline.locked_write_transaction", new=_fake_locked_tx)
@patch("workforce_intelligence.orchestration.pipeline.release_lock")
@patch("workforce_intelligence.orchestration.pipeline.acquire_lock")
@patch("workforce_intelligence.orchestration.pipeline.publish_snapshot", return_value=55)
@patch("workforce_intelligence.orchestration.pipeline._apply_privacy_gate", side_effect=lambda b, *_args: (b, "BASELINE_FIRST_SNAPSHOT"))
@patch("workforce_intelligence.orchestration.pipeline.build_aggregates")
@patch("workforce_intelligence.orchestration.pipeline.load_ingestion_batch", return_value=20)
def test_run_pipeline_routes_stages_to_separate_engines(
    mock_load, mock_agg, mock_verify, mock_pub, mock_acq, mock_rel, mock_handoff, tmp_path: Path
):
    from workforce_intelligence.orchestration.refresh_handoff import RefreshHandoffResult
    mock_handoff.return_value = RefreshHandoffResult(refresh_id=77, refresh_status="SUCCEEDED", pbi_refresh_request_id="s1")

    csv_path = _write_sample_csv(tmp_path)
    ingest_eng = _mock_engine_for_pipeline(existing_row=None, job_id=101)
    proc_eng = _mock_engine_for_pipeline(existing_row=None, job_id=101)
    pub_eng = _mock_engine_for_pipeline(existing_row=None, job_id=101)

    res = run_pipeline(
        ingest_eng,
        lambda: pub_eng,
        csv_path,
        "worker-1",
        semantic_model_id="model-1",
        refresh_client=StubRefreshClient(),
        proc_engine=proc_eng,
        pub_engine=pub_eng,
    )
    assert res.snapshot_id == 55
    assert mock_acq.call_args_list[0].args[0] is proc_eng
    assert mock_acq.call_args_list[1].args[0] is ingest_eng
    assert mock_load.call_args.args[0] is ingest_eng
    assert proc_eng.connect.called and proc_eng.begin.called
    assert mock_acq.call_args_list[2].args[0] is proc_eng
    assert mock_acq.call_args_list[3].args[0] is pub_eng
    assert mock_pub.call_args.args[0] is pub_eng
    assert mock_handoff.call_args.args[0] is pub_eng


@patch("workforce_intelligence.orchestration.pipeline.locked_write_transaction", new=_fake_locked_tx)
@patch("workforce_intelligence.orchestration.pipeline.release_lock")
@patch("workforce_intelligence.orchestration.pipeline.acquire_lock")
@patch("workforce_intelligence.orchestration.pipeline.publish_snapshot")
@patch("workforce_intelligence.orchestration.pipeline.load_ingestion_batch", return_value=20)
def test_run_pipeline_skips_when_job_appears_before_second_process_lock(
    mock_load, mock_pub, mock_acq, mock_rel, tmp_path: Path
):
    csv_path = _write_sample_csv(tmp_path)
    engine = _mock_engine_for_pipeline(existing_row=None, job_id=101)
    res_obj = engine.connect.return_value.__enter__.return_value.execute.return_value
    res_obj.fetchone.side_effect = [None, (88, 20), (99,)]

    res = run_pipeline(
        engine,
        lambda: engine,
        csv_path,
        "worker-1",
        semantic_model_id="model-1",
        refresh_client=StubRefreshClient(),
    )
    assert res.processing_status == "SKIPPED_IDEMPOTENT"
    assert res.publication_status == "SKIPPED_IDEMPOTENT"
    assert res.job_id == 88
    assert res.snapshot_id == 99
    mock_pub.assert_not_called()
    assert mock_rel.call_count == 3
