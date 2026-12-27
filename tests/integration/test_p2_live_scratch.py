"""P2-5 Live PostgreSQL Integration Suite (runs against disposable clone wi_p25_int_*)."""

import os
import pytest
from sqlalchemy import event, text
from sqlalchemy.exc import OperationalError, ProgrammingError

from workforce_intelligence.config import Settings
from workforce_intelligence.db.engine import create_service_engine
from workforce_intelligence.db.lock import (
    LeaseExpiredOrLostError,
    acquire_lock,
    locked_write_transaction,
    make_worker_id,
    release_lock,
)
from workforce_intelligence.publication.aggregator import build_aggregates
from workforce_intelligence.publication.publisher import create_publication_evidence, publish_snapshot
from workforce_intelligence.publication.recovery import reconcile_uncertain_publication


def _clone_settings() -> Settings:
    db = os.getenv("WI_P25_CLONE_DB", "")
    assert db.startswith("wi_p25_int_"), f"Refusing non-clone DB: {db!r}"
    return Settings(
        _env_file=None,
        db_host="127.0.0.1",
        db_port=5432,
        db_name=db,
        db_user="postgres",
        db_password=os.environ["WI_DB_PASSWORD"],
    )


def _assert_clone_db(conn, expected_db: str) -> None:
    actual = conn.execute(text("SELECT current_database()")).scalar_one()
    assert actual == expected_db, f"Expected clone DB {expected_db}, got {actual}"


def _sample_records() -> list[dict]:
    return [
        {"Department": "Sales", "JobLevel": 2, "Gender": "Female", "Age": 34, "JobRole": "Sales Executive",
         "Attrition": "Yes", "MonthlyIncome": "5000.00", "PerformanceRating": 3, "YearsAtCompany": 5, "YearsSinceLastPromotion": 1},
        {"Department": "Sales", "JobLevel": 2, "Gender": "Female", "Age": 34, "JobRole": "Sales Executive",
         "Attrition": "No", "MonthlyIncome": "7000.00", "PerformanceRating": 3, "YearsAtCompany": 5, "YearsSinceLastPromotion": 1},
    ]


@pytest.mark.skipif(not os.getenv("WI_P25_CLONE_DB") or not os.getenv("WI_DB_PASSWORD"), reason="Disposable clone env not set")
def test_p25_int_01_rolled_back():
    s = _clone_settings()
    actor = make_worker_id()
    eng = create_service_engine(s, actor_id=actor)
    orig_do_commit = eng.dialect.do_commit
    try:
        with eng.begin() as conn:
            _assert_clone_db(conn, s.db_name)
            bid = conn.execute(text("INSERT INTO wi_ingest.ingestion_batch (source_filename, source_checksum_sha256, file_size_bytes, record_count_raw, ingested_by) VALUES ('p25_1.csv', repeat('a',64), 10, 1, :a) RETURNING batch_id"), {"a": actor}).scalar_one()
            jid = conn.execute(text("INSERT INTO wi_process.processing_job (batch_id, git_commit_hash, validation_config_version, idempotency_key, job_status, completed_at) VALUES (:b, repeat('b',40), 'v1', repeat('1',64), 'SUCCESS', now()) RETURNING job_id"), {"b": bid}).scalar_one()

        captured: dict[str, int | bool] = {"audit_executed": False}

        def _on_after_cursor_execute(conn, cursor, statement, parameters, context, executemany):
            if "INSERT INTO wi_audit.audit_log" in statement and isinstance(parameters, dict) and "sid" in parameters:
                captured["expected_sid"] = int(parameters["sid"])
                captured["audit_executed"] = True

        def _abort_before_commit(dbapi_connection):
            raise RuntimeError("simulated_rollback")

        acquire_lock(eng, actor, "PUBLISH", ttl_seconds=60)
        event.listen(eng, "after_cursor_execute", _on_after_cursor_execute)
        eng.dialect.do_commit = _abort_before_commit
        try:
            with pytest.raises(RuntimeError, match="simulated_rollback"):
                b = build_aggregates(_sample_records())
            publish_snapshot(eng, actor, jid, bid, b, "s1", "p1", "r1", "a" * 64, create_publication_evidence(jid, "a" * 64, b, expected_checksum="a" * 64, csv_validated=True, privacy_verified=True, suppression_applied=True, t_priv_07_status="BASELINE_FIRST_SNAPSHOT"))
        finally:
            eng.dialect.do_commit = orig_do_commit
            event.remove(eng, "after_cursor_execute", _on_after_cursor_execute)
            release_lock(eng, actor)
        assert captured["audit_executed"] is True
        expected_sid = int(captured["expected_sid"])
        eng.dispose()

        fresh = create_service_engine(s, actor_id=make_worker_id())
        try:
            with fresh.connect() as conn:
                _assert_clone_db(conn, s.db_name)
                assert conn.execute(text("SELECT count(*) FROM wi_pub.published_snapshot WHERE job_id = :j"), {"j": jid}).scalar_one() == 0
                assert conn.execute(text("SELECT count(*) FROM wi_pub.publication_manifest WHERE snapshot_id = :sid"), {"sid": expected_sid}).scalar_one() == 0
                for agg_tbl in (
                    "agg_workforce_overview",
                    "agg_attrition_patterns",
                    "agg_compensation_performance",
                    "agg_tenure_career_development",
                ):
                    assert conn.execute(text(f"SELECT count(*) FROM wi_report.{agg_tbl} WHERE snapshot_id = :sid"), {"sid": expected_sid}).scalar_one() == 0
                assert conn.execute(text("SELECT job_status FROM wi_process.processing_job WHERE job_id = :j"), {"j": jid}).scalar_one() == "SUCCESS"
                assert conn.execute(
                    text("""
                        SELECT count(*)
                        FROM wi_audit.audit_log
                        WHERE event_type = 'SNAPSHOT_PUBLISHED'
                          AND target_entity = 'published_snapshot'
                          AND target_id = :s
                    """),
                    {"s": expected_sid},
                ).scalar_one() == 0
            res = reconcile_uncertain_publication(fresh, jid)
            assert res.outcome == "ROLLED_BACK" and res.snapshot_id is None
        finally:
            fresh.dispose()
    finally:
        eng.dispose()


@pytest.mark.skipif(not os.getenv("WI_P25_CLONE_DB") or not os.getenv("WI_DB_PASSWORD"), reason="Disposable clone env not set")
def test_p25_int_02_committed_lost_ack():
    s = _clone_settings()
    actor = make_worker_id()
    eng = create_service_engine(s, actor_id=actor)
    orig_do_commit = eng.dialect.do_commit
    try:
        with eng.begin() as conn:
            _assert_clone_db(conn, s.db_name)
            bid = conn.execute(text("INSERT INTO wi_ingest.ingestion_batch (source_filename, source_checksum_sha256, file_size_bytes, record_count_raw, ingested_by) VALUES ('p25_2.csv', repeat('a',64), 10, 1, :a) RETURNING batch_id"), {"a": actor}).scalar_one()
            jid = conn.execute(text("INSERT INTO wi_process.processing_job (batch_id, git_commit_hash, validation_config_version, idempotency_key, job_status, completed_at) VALUES (:b, repeat('b',40), 'v1', repeat('2',64), 'SUCCESS', now()) RETURNING job_id"), {"b": bid}).scalar_one()

        acquire_lock(eng, actor, "PUBLISH", ttl_seconds=60)

        def _commit_then_lose_ack(dbapi_connection):
            orig_do_commit(dbapi_connection)
            raise OperationalError("COMMIT", {}, Exception("simulated lost commit acknowledgement"))

        eng.dialect.do_commit = _commit_then_lose_ack
        try:
            with pytest.raises(OperationalError, match="lost commit acknowledgement"):
                b = build_aggregates(_sample_records())
            publish_snapshot(eng, actor, jid, bid, b, "s1", "p1", "r1", "a" * 64, create_publication_evidence(jid, "a" * 64, b, expected_checksum="a" * 64, csv_validated=True, privacy_verified=True, suppression_applied=True, t_priv_07_status="BASELINE_FIRST_SNAPSHOT"))
        finally:
            eng.dialect.do_commit = orig_do_commit
            release_lock(eng, actor)
        eng.dispose()

        fresh = create_service_engine(s, actor_id=make_worker_id())
        try:
            with fresh.connect() as conn:
                _assert_clone_db(conn, s.db_name)
                snap_row = conn.execute(text("SELECT snapshot_id, is_eligible_for_reporting FROM wi_pub.published_snapshot WHERE job_id = :j"), {"j": jid}).fetchone()
                assert snap_row is not None and snap_row[1] is True
                expected_sid = int(snap_row[0])
                assert conn.execute(text("SELECT active_snapshot_id FROM wi_pub.active_snapshot_pointer WHERE pointer_id = 1")).scalar_one() == expected_sid
                assert conn.execute(text("SELECT count(*) FROM wi_pub.publication_manifest WHERE snapshot_id = :s"), {"s": expected_sid}).scalar_one() == 1
                for agg_tbl in (
                    "agg_workforce_overview",
                    "agg_attrition_patterns",
                    "agg_compensation_performance",
                    "agg_tenure_career_development",
                ):
                    assert conn.execute(text(f"SELECT count(*) FROM wi_report.{agg_tbl} WHERE snapshot_id = :s"), {"s": expected_sid}).scalar_one() >= 1
                assert conn.execute(text("SELECT count(*) FROM wi_audit.audit_log WHERE event_type = 'SNAPSHOT_PUBLISHED' AND target_entity = 'published_snapshot' AND target_id = :s"), {"s": expected_sid}).scalar_one() == 1
            res = reconcile_uncertain_publication(fresh, jid)
            assert res.outcome == "COMMITTED" and res.snapshot_id == expected_sid
        finally:
            fresh.dispose()
    finally:
        eng.dispose()


@pytest.mark.skipif(not os.getenv("WI_P25_CLONE_DB") or not os.getenv("WI_DB_PASSWORD"), reason="Disposable clone env not set")
def test_p25_int_03_escalate_ineligible_and_pointer_mismatch():
    s = _clone_settings()
    actor = make_worker_id()
    eng = create_service_engine(s, actor_id=actor)
    try:
        with eng.begin() as conn:
            _assert_clone_db(conn, s.db_name)
            bid = conn.execute(text("INSERT INTO wi_ingest.ingestion_batch (source_filename, source_checksum_sha256, file_size_bytes, record_count_raw, ingested_by) VALUES ('p25_3.csv', repeat('a',64), 10, 1, :a) RETURNING batch_id"), {"a": actor}).scalar_one()
            j_s1 = conn.execute(text("INSERT INTO wi_process.processing_job (batch_id, git_commit_hash, validation_config_version, idempotency_key, job_status, completed_at) VALUES (:b, repeat('b',40), 'v1', repeat('3',64), 'SUCCESS', now()) RETURNING job_id"), {"b": bid}).scalar_one()
            j_s2 = conn.execute(text("INSERT INTO wi_process.processing_job (batch_id, git_commit_hash, validation_config_version, idempotency_key, job_status, completed_at) VALUES (:b, repeat('b',40), 'v1', repeat('4',64), 'SUCCESS', now()) RETURNING job_id"), {"b": bid}).scalar_one()
            j_in = conn.execute(text("INSERT INTO wi_process.processing_job (batch_id, git_commit_hash, validation_config_version, idempotency_key, job_status, completed_at) VALUES (:b, repeat('b',40), 'v1', repeat('5',64), 'SUCCESS', now()) RETURNING job_id"), {"b": bid}).scalar_one()

        acquire_lock(eng, actor, "PUBLISH", ttl_seconds=60)
        try:
            b1 = build_aggregates(_sample_records())
            s1 = publish_snapshot(eng, actor, j_s1, bid, b1, "s1", "p1", "r1", "a" * 64, create_publication_evidence(j_s1, "a" * 64, b1, expected_checksum="a" * 64, csv_validated=True, privacy_verified=True, suppression_applied=True, t_priv_07_status="BASELINE_FIRST_SNAPSHOT"))
            b2 = build_aggregates(_sample_records())
            _s2 = publish_snapshot(eng, actor, j_s2, bid, b2, "s1", "p1", "r1", "a" * 64, create_publication_evidence(j_s2, "a" * 64, b2, expected_checksum="a" * 64, csv_validated=True, privacy_verified=True, suppression_applied=True, t_priv_07_status="BASELINE_FIRST_SNAPSHOT"))
            with locked_write_transaction(eng, actor) as conn:
                conn.execute(text("UPDATE wi_pub.active_snapshot_pointer SET active_snapshot_id = :s1, updated_by = :a WHERE pointer_id = 1"), {"s1": s1, "a": actor})
                conn.execute(text("INSERT INTO wi_pub.published_snapshot (job_id, batch_id, is_eligible_for_reporting) VALUES (:j, :b, FALSE)"), {"j": j_in, "b": bid})
        finally:
            release_lock(eng, actor)
        eng.dispose()

        fresh = create_service_engine(s, actor_id=make_worker_id())
        try:
            with fresh.connect() as conn:
                _assert_clone_db(conn, s.db_name)
            assert reconcile_uncertain_publication(fresh, j_in).outcome == "ESCALATE"
            assert reconcile_uncertain_publication(fresh, j_s2).outcome == "ESCALATE"
        finally:
            fresh.dispose()
    finally:
        eng.dispose()


@pytest.mark.skipif(not os.getenv("WI_P25_CLONE_DB") or not os.getenv("WI_DB_PASSWORD"), reason="Disposable clone env not set")
def test_p25_int_04_reader_isolation_and_05_lease_expiry():
    s = _clone_settings()
    actor = make_worker_id()
    eng = create_service_engine(s, actor_id=actor)
    try:
        with eng.connect() as conn:
            _assert_clone_db(conn, s.db_name)
            conn.execute(text("SET ROLE wi_report_reader"))
            for vw in ("vw_workforce_overview", "vw_attrition_patterns", "vw_compensation_performance", "vw_tenure_career_development"):
                conn.execute(text(f"SELECT count(*) FROM wi_report.{vw}"))
            for denied in (
                "wi_report.agg_workforce_overview", "wi_report.agg_attrition_patterns",
                "wi_report.agg_compensation_performance", "wi_report.agg_tenure_career_development",
                "wi_ingest.source_record", "wi_process.processing_outcome",
                "wi_pub.published_snapshot", "wi_audit.audit_log",
            ):
                with pytest.raises(ProgrammingError) as exc:
                    conn.execute(text(f"SELECT 1 FROM {denied} LIMIT 1"))
                assert "42501" in str(exc.value.orig.sqlstate)
                conn.rollback()
                conn.execute(text("SET ROLE wi_report_reader"))

        acquire_lock(eng, actor, "P25_EXPIRY", ttl_seconds=-1)
        try:
            with pytest.raises(LeaseExpiredOrLostError):
                with locked_write_transaction(eng, actor):
                    pass
        finally:
            release_lock(eng, actor)

        with eng.connect() as conn:
            row = conn.execute(text("SELECT is_locked, locked_by FROM wi_audit.processing_lock WHERE lock_id = 1")).fetchone()
            assert row == (False, None)
    finally:
        eng.dispose()
