"""P2-6 Stage 4: End-to-end disposable-clone integration suite (wi_p26_e2e_*)."""

import os
from pathlib import Path

import pytest
from sqlalchemy import text

from workforce_intelligence.config import Settings
from workforce_intelligence.db.engine import create_service_engine
from workforce_intelligence.db.lock import make_worker_id
from workforce_intelligence.orchestration.pipeline import run_pipeline
from workforce_intelligence.orchestration.refresh_handoff import StubRefreshClient


def _clone_settings() -> Settings:
    db = os.getenv("WI_P26_CLONE_DB", "")
    assert db.startswith("wi_p26_e2e_"), f"Refusing non-clone DB: {db!r}"
    return Settings(
        _env_file=None,
        db_host="127.0.0.1",
        db_port=5432,
        db_name=db,
        db_user="postgres",
        db_password=os.environ["WI_DB_PASSWORD"],
    )


def _write_e2e_csv(tmp_path: Path) -> Path:
    p = tmp_path / "e2e_workforce.csv"
    p.write_text(
        "EmployeeNumber,Department,JobLevel,Gender,Age,JobRole,Attrition,MonthlyIncome,PerformanceRating,YearsAtCompany,YearsSinceLastPromotion\n"
        "2001,Sales,2,Female,34,Sales Executive,Yes,5000,3,5,1\n"
        "2002,Sales,2,Female,34,Sales Executive,No,7000,3,5,1\n",
        encoding="utf-8",
    )
    return p


@pytest.mark.skipif(
    not os.getenv("WI_P26_CLONE_DB") or not os.getenv("WI_DB_PASSWORD"),
    reason="Disposable clone env not set",
)
def test_p26_e2e_pipeline_idempotency_and_forced_rerun(tmp_path: Path):
    s = _clone_settings()
    actor = make_worker_id()
    eng = create_service_engine(s, actor_id=actor)
    csv_path = _write_e2e_csv(tmp_path)
    try:
        # 1. Full E2E run
        res1 = run_pipeline(
            eng,
            lambda: create_service_engine(s, actor_id=make_worker_id()),
            csv_path,
            actor,
            semantic_model_id="wi-hr-e2e-model",
            refresh_client=StubRefreshClient(request_id="stub-e2e-1"),
            confirmed_refresh_outcome="SUCCEEDED",
        )
        assert res1.processing_status == "SUCCESS"
        assert res1.publication_status == "COMMITTED"
        assert res1.snapshot_id is not None
        assert res1.refresh_status == "ABANDONED"
        assert res1.refresh_id is not None

        # Verify active_snapshot_pointer, all aggregate tables, and wi_report_reader views
        with eng.connect() as conn:
            ptr = conn.execute(
                text("SELECT active_snapshot_id FROM wi_pub.active_snapshot_pointer WHERE pointer_id = 1")
            ).scalar_one()
            assert ptr == res1.snapshot_id
            for tbl in (
                "agg_workforce_overview",
                "agg_attrition_by_role",
                "agg_attrition_by_tenure",
                "agg_compensation_performance",
                "agg_tenure_career_development",
            ):
                assert conn.execute(
                    text(f"SELECT count(*) FROM wi_report.{tbl} WHERE snapshot_id = :s"),
                    {"s": res1.snapshot_id},
                ).scalar_one() >= 1

        # 2. Idempotent rerun (force_rerun=False)
        res2 = run_pipeline(
            eng,
            lambda: create_service_engine(s, actor_id=make_worker_id()),
            csv_path,
            actor,
            semantic_model_id="wi-hr-e2e-model",
            refresh_client=StubRefreshClient(),
            force_rerun=False,
        )
        assert res2.processing_status == "SKIPPED_IDEMPOTENT"
        assert res2.publication_status == "SKIPPED_IDEMPOTENT"
        assert res2.snapshot_id == res1.snapshot_id
        assert res2.refresh_status == "NOT_RUN"

        # 3. Forced rerun (force_rerun=True, DB-11)
        res3 = run_pipeline(
            eng,
            lambda: create_service_engine(s, actor_id=make_worker_id()),
            csv_path,
            actor,
            semantic_model_id="wi-hr-e2e-model",
            refresh_client=StubRefreshClient(request_id="stub-e2e-2"),
            force_rerun=True,
            confirmed_refresh_outcome="FAILED",
        )
        assert res3.processing_status == "SUCCESS"
        assert res3.publication_status == "COMMITTED"
        assert res3.snapshot_id != res1.snapshot_id
        assert res3.refresh_status == "ABANDONED"
    finally:
        eng.dispose()
