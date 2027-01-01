"""P2-6 Stage 2: End-to-end orchestration pipeline."""

from dataclasses import dataclass
import hashlib
import json
from pathlib import Path
import re
import subprocess
from typing import Any, Callable, Literal

import pandas as pd
from sqlalchemy import text
from sqlalchemy.engine import Engine

from workforce_intelligence.db.lock import (
    LeaseExpiredOrLostError,
    acquire_lock,
    locked_write_transaction,
    release_lock,
)
from workforce_intelligence.ingestion.loader import load_ingestion_batch, load_source_rows
from workforce_intelligence.ingestion.validator import validate_csv
from workforce_intelligence.orchestration.refresh_handoff import (
    RefreshClient,
    execute_refresh_handoff,
)
from workforce_intelligence.privacy.suppression import apply_privacy_gate_to_bundle
from workforce_intelligence.privacy.verifier import PrivacyVerificationError, verify_cohort_differencing_general
from workforce_intelligence.processing.classifier import ClassifiedOutcome, SourceRow, classify_batch_records
from workforce_intelligence.publication.aggregator import build_aggregates
from workforce_intelligence.publication.publisher import create_publication_evidence, publish_snapshot
from workforce_intelligence.publication.recovery import reconcile_uncertain_publication


class EscalationRequiredError(RuntimeError):
    """Raised when uncertain-COMMIT reconciliation returns ESCALATE."""


class UncertainCommitError(RuntimeError):
    """Raised when COMMIT was attempted and its outcome is unknown."""

    def __init__(self, job_id: int, cause: BaseException) -> None:
        super().__init__(f"Uncertain COMMIT outcome for job_id={job_id}: {cause}")
        self.job_id = job_id
        self.cause = cause


@dataclass(frozen=True)
class PipelineResult:
    job_id: int
    batch_id: int | None
    processing_status: str   # SUCCESS | SKIPPED_IDEMPOTENT | FAILED
    publication_status: str  # COMMITTED | SKIPPED_IDEMPOTENT | ROLLED_BACK | ESCALATED | NOT_RUN
    snapshot_id: int | None
    refresh_status: str      # SUCCEEDED | FAILED | IN_PROGRESS | NOT_RUN
    refresh_id: int | None


_GIT_HASH_RE = re.compile(r"^[0-9a-f]{40}$")


def resolve_git_commit_hash() -> str:
    """Resolve and validate the 40-char lowercase hex Git commit hash."""
    out = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    if not _GIT_HASH_RE.fullmatch(out):
        raise ValueError(f"Invalid git_commit_hash resolved from HEAD: {out!r}")
    return out


def compute_idempotency_key(
    source_checksum_sha256: str,
    git_commit_hash: str,
    validation_config_version: str,
) -> str:
    payload = f"{source_checksum_sha256}:{git_commit_hash}:{validation_config_version}".encode("utf-8")
    return hashlib.sha256(payload).hexdigest()


def _find_existing_success_job(proc_conn: Any, pub_eng: Engine, idempotency_key: str) -> tuple[int, int, int | None] | None:
    existing = proc_conn.execute(
        text("""
            SELECT job_id, batch_id
            FROM wi_process.processing_job
            WHERE idempotency_key = :ikey
              AND is_forced_rerun = FALSE
              AND job_status = 'SUCCESS'
            ORDER BY job_id DESC
            LIMIT 1
        """),
        {"ikey": idempotency_key},
    ).fetchone()
    if existing is None:
        return None
    jid, bid = int(existing[0]), int(existing[1])
    with pub_eng.connect() as pub_conn:
        snap = pub_conn.execute(
            text("""
                SELECT snapshot_id
                FROM wi_pub.published_snapshot
                WHERE job_id = :jid AND is_eligible_for_reporting = TRUE
                ORDER BY snapshot_id DESC
                LIMIT 1
            """),
            {"jid": jid},
        ).fetchone()
    return jid, bid, (int(snap[0]) if snap is not None else None)


def _load_accepted_outcomes(conn: Any, job_id: int) -> list[dict[str, Any]]:
    rows = conn.execute(
        text("""
            SELECT transformed_payload
            FROM wi_process.processing_outcome
            WHERE job_id = :jid
              AND classification IN ('ACCEPTED', 'ACCEPTED_WITH_WARNING')
              AND transformed_payload IS NOT NULL
            ORDER BY outcome_id
        """),
        {"jid": job_id},
    ).fetchall()
    return [r[0] for r in rows]


def _persist_processing_outcomes(conn: Any, job_id: int, batch_id: int, outcomes: list[ClassifiedOutcome]) -> None:
    by_emp: dict[str, list[ClassifiedOutcome]] = {}
    for o in outcomes:
        if o.employee_number is not None and o.is_conflicting is not None:
            by_emp.setdefault(o.employee_number, []).append(o)

    dup_group_ids: dict[str, int] = {}
    for emp, members in by_emp.items():
        if len(members) > 1:
            gid = int(
                conn.execute(
                    text("""
                        INSERT INTO wi_process.duplicate_group (job_id, employee_number, is_conflicting)
                        VALUES (:jid, :emp, :conf)
                        RETURNING duplicate_group_id
                    """),
                    {"jid": job_id, "emp": emp, "conf": bool(members[0].is_conflicting)},
                ).scalar_one()
            )
            dup_group_ids[emp] = gid

    for o in outcomes:
        gid = dup_group_ids.get(o.employee_number) if o.employee_number is not None else None
        wf_json = json.dumps(o.warning_flags, sort_keys=True) if o.warning_flags is not None else None
        tp_json = json.dumps(o.transformed_payload, sort_keys=True) if o.transformed_payload is not None else None
        conn.execute(
            text("""
                INSERT INTO wi_process.processing_outcome
                    (job_id, batch_id, source_record_id, duplicate_group_id, classification,
                     employee_number, warning_flags, quarantine_reason, transformed_payload, canonical_business_hash)
                VALUES (:jid, :bid, :srid, :gid, :cls, :emp, CAST(:wf AS jsonb), :qr, CAST(:tp AS jsonb), :cbh)
            """),
            {
                "jid": job_id, "bid": batch_id, "srid": o.source_record_id, "gid": gid,
                "cls": o.classification, "emp": o.employee_number, "wf": wf_json,
                "qr": o.quarantine_reason, "tp": tp_json, "cbh": o.canonical_business_hash,
            },
        )


def _apply_privacy_gate(bundle: Any, pub_eng: Engine | None = None) -> tuple[Any, str]:
    """Run fail-closed privacy suppression/verification across all 4 views and T-PRIV-07."""
    transformed = apply_privacy_gate_to_bundle(bundle)
    t_priv_07_status = "BASELINE_FIRST_SNAPSHOT"
    if pub_eng is not None:
        with pub_eng.connect() as conn:
            ptr = conn.execute(
                text("""
                    SELECT p.active_snapshot_id
                    FROM wi_pub.active_snapshot_pointer p
                    JOIN wi_pub.published_snapshot s ON s.snapshot_id = p.active_snapshot_id
                    WHERE p.pointer_id = 1 AND s.is_eligible_for_reporting = TRUE
                """)
            ).fetchone()
            if ptr is not None:
                prior_sid = int(ptr[0])
                prior_rows = conn.execute(
                    text("""
                        SELECT department, job_level, gender, age_band, headcount, attrition_yes_count
                        FROM wi_report.agg_workforce_overview
                        WHERE snapshot_id = :sid
                    """),
                    {"sid": prior_sid},
                ).fetchall()
                if not prior_rows:
                    raise PrivacyVerificationError(f"T-PRIV-07 FAIL: Prior eligible snapshot {prior_sid} has unreadable/empty aggregates")
                prior_n = {(str(r[0]), str(r[1]), str(r[2]), str(r[3])): (None if r[4] is None else int(r[4])) for r in prior_rows}
                prior_y = {(str(r[0]), str(r[1]), str(r[2]), str(r[3])): (None if r[5] is None else int(r[5])) for r in prior_rows}
                new_n = {(str(r["department"]), str(r["job_level"]), str(r["gender"]), str(r["age_band"])): (None if r["headcount"] is None else int(r["headcount"])) for r in transformed.workforce_overview}
                new_y = {(str(r["department"]), str(r["job_level"]), str(r["gender"]), str(r["age_band"])): (None if r["attrition_yes_count"] is None else int(r["attrition_yes_count"])) for r in transformed.workforce_overview}
                verify_cohort_differencing_general(prior_n, new_n, prior_y, new_y)
                t_priv_07_status = "VERIFIED"
    return transformed, t_priv_07_status


def run_pipeline(
    engine: Engine,
    fresh_engine_factory: Callable[[], Engine],
    csv_path: Path,
    actor: str,
    *,
    semantic_model_id: str,
    refresh_client: RefreshClient,
    git_commit_hash: str | None = None,
    validation_config_version: str = "v1",
    source_version_ref: str = "v1",
    processing_version_ref: str = "v1",
    reporting_dataset_version: str = "v1",
    force_rerun: bool = False,
    confirmed_refresh_outcome: Literal["SUCCEEDED", "FAILED"] | None = None,
    proc_engine: Engine | None = None,
    pub_engine: Engine | None = None,
) -> PipelineResult:
    """Execute ingestion, processing, privacy gate, locked publication, and refresh handoff."""
    proc_eng = proc_engine if proc_engine is not None else engine
    pub_eng = pub_engine if pub_engine is not None else engine

    resolved_git_hash = resolve_git_commit_hash() if git_commit_hash is None else git_commit_hash
    if not _GIT_HASH_RE.fullmatch(resolved_git_hash):
        raise ValueError(f"Invalid git_commit_hash (expected 40 lowercase hex chars): {resolved_git_hash!r}")

    df, checksum = validate_csv(csv_path)
    idempotency_key = compute_idempotency_key(checksum, resolved_git_hash, validation_config_version)

    recovered_job: tuple[int, int] | None = None
    if not force_rerun:
        precheck_lock_held = False
        precheck_lease_lost = False
        acquire_lock(proc_eng, actor, "PROCESS", ttl_seconds=300)
        precheck_lock_held = True
        try:
            with proc_eng.connect() as conn:
                found = _find_existing_success_job(conn, pub_eng, idempotency_key)
                if found is not None:
                    ex_jid, ex_bid, ex_sid = found
                    if ex_sid is not None:
                        return PipelineResult(
                            job_id=ex_jid,
                            batch_id=ex_bid,
                            processing_status="SKIPPED_IDEMPOTENT",
                            publication_status="SKIPPED_IDEMPOTENT",
                            snapshot_id=ex_sid,
                            refresh_status="NOT_RUN",
                            refresh_id=None,
                        )
                    recovered_job = (ex_jid, ex_bid)
        except LeaseExpiredOrLostError:
            precheck_lease_lost = True
            raise
        finally:
            if precheck_lock_held and not precheck_lease_lost:
                release_lock(proc_eng, actor)

    if recovered_job is not None:
        job_id, batch_id = recovered_job
        with proc_eng.connect() as conn:
            accepted_payloads = _load_accepted_outcomes(conn, job_id)
    else:
        ingest_lock_held = False
        ingest_lease_lost = False
        acquire_lock(engine, actor, "INGEST", ttl_seconds=300)
        ingest_lock_held = True
        try:
            batch_id = load_ingestion_batch(engine, actor, csv_path, checksum, df)
        except LeaseExpiredOrLostError:
            ingest_lease_lost = True
            raise
        finally:
            if ingest_lock_held and not ingest_lease_lost:
                release_lock(engine, actor)

        proc_lock_held = False
        proc_lease_lost = False
        acquire_lock(proc_eng, actor, "PROCESS", ttl_seconds=300)
        proc_lock_held = True
        try:
            with locked_write_transaction(proc_eng, actor) as conn:
                if not force_rerun:
                    found = _find_existing_success_job(conn, pub_eng, idempotency_key)
                    if found is not None:
                        ex_jid, ex_bid, ex_sid = found
                        if ex_sid is not None:
                            return PipelineResult(
                                job_id=ex_jid,
                                batch_id=ex_bid,
                                processing_status="SKIPPED_IDEMPOTENT",
                                publication_status="SKIPPED_IDEMPOTENT",
                                snapshot_id=ex_sid,
                                refresh_status="NOT_RUN",
                                refresh_id=None,
                            )
                        job_id, batch_id = ex_jid, ex_bid
                        accepted_payloads = _load_accepted_outcomes(conn, job_id)
                        found_unpub = True
                    else:
                        found_unpub = False
                else:
                    found_unpub = False

                if not found_unpub:
                    job_id = int(
                        conn.execute(
                            text("""
                                INSERT INTO wi_process.processing_job
                                    (batch_id, git_commit_hash, validation_config_version, idempotency_key, is_forced_rerun, job_status)
                                VALUES (:bid, :gch, :vcv, :ikey, :fr, 'RUNNING')
                                RETURNING job_id
                            """),
                            {
                                "bid": batch_id,
                                "gch": resolved_git_hash,
                                "vcv": validation_config_version,
                                "ikey": idempotency_key,
                                "fr": force_rerun,
                            },
                        ).scalar_one()
                    )

            if not found_unpub:
                try:
                    raw_rows = load_source_rows(engine, batch_id)
                    source_rows = [
                        SourceRow(
                            source_record_id=int(r["source_record_id"]),
                            source_row_number=int(r["source_row_number"]),
                            employee_number=r["employee_number"],
                            raw_payload=r["raw_payload"],
                        )
                        for r in raw_rows
                    ]
                    outcomes = classify_batch_records(source_rows)
                    accepted_payloads = [
                        o.transformed_payload
                        for o in outcomes
                        if o.classification in ("ACCEPTED", "ACCEPTED_WITH_WARNING") and o.transformed_payload is not None
                    ]
                    with locked_write_transaction(proc_eng, actor) as conn:
                        _persist_processing_outcomes(conn, job_id, batch_id, outcomes)
                        conn.execute(
                            text("UPDATE wi_process.processing_job SET job_status = 'SUCCESS', completed_at = clock_timestamp() WHERE job_id = :jid"),
                            {"jid": job_id},
                        )
                except LeaseExpiredOrLostError:
                    proc_lease_lost = True
                    raise
                except Exception:
                    with locked_write_transaction(proc_eng, actor) as conn:
                        conn.execute(
                            text("UPDATE wi_process.processing_job SET job_status = 'FAILED', completed_at = clock_timestamp() WHERE job_id = :jid"),
                            {"jid": job_id},
                        )
                    raise
        except LeaseExpiredOrLostError:
            proc_lease_lost = True
            raise
        finally:
            if proc_lock_held and not proc_lease_lost:
                release_lock(proc_eng, actor)

    # Privacy gate & aggregate completeness before acquiring publish lock
    bundle = build_aggregates(accepted_payloads)
    bundle.validate_non_empty()
    bundle, t_priv_07_status = _apply_privacy_gate(bundle, pub_eng)

    snapshot_id: int | None = None
    pub_status = "NOT_RUN"
    lock_held = False
    lease_lost = False
    escalated = False

    acquire_lock(pub_eng, actor, "PUBLISH", ttl_seconds=300)
    lock_held = True
    try:
        snapshot_id = publish_snapshot(
            pub_eng,
            actor,
            job_id,
            batch_id,
            bundle,
            source_version_ref,
            processing_version_ref,
            reporting_dataset_version,
            checksum,
            create_publication_evidence(
                job_id,
                checksum,
                bundle,
                expected_checksum=checksum,
                csv_validated=True,
                privacy_verified=True,
                suppression_applied=True,
                t_priv_07_status=t_priv_07_status,
            ),
        )
        pub_status = "COMMITTED"
    except LeaseExpiredOrLostError:
        lease_lost = True
        raise
    except UncertainCommitError:
        fresh = fresh_engine_factory()
        try:
            rec = reconcile_uncertain_publication(fresh, job_id)
        finally:
            fresh.dispose()
        if rec.outcome == "COMMITTED":
            snapshot_id = rec.snapshot_id
            pub_status = "COMMITTED"
        elif rec.outcome == "ROLLED_BACK":
            return PipelineResult(
                job_id=job_id,
                batch_id=batch_id,
                processing_status="SUCCESS",
                publication_status="ROLLED_BACK",
                snapshot_id=None,
                refresh_status="NOT_RUN",
                refresh_id=None,
            )
        else:
            escalated = True
            raise EscalationRequiredError(rec.detail)
    finally:
        if lock_held and not lease_lost and not escalated:
            release_lock(pub_eng, actor)

    assert snapshot_id is not None
    handoff = execute_refresh_handoff(
        pub_eng,
        refresh_client,
        semantic_model_id,
        snapshot_id,
        confirmed_outcome=confirmed_refresh_outcome,
    )
    return PipelineResult(
        job_id=job_id,
        batch_id=batch_id,
        processing_status="SUCCESS",
        publication_status=pub_status,
        snapshot_id=snapshot_id,
        refresh_status=handoff.refresh_status,
        refresh_id=handoff.refresh_id,
    )
