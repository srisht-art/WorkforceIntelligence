"""P2-6 Stage 2: End-to-end orchestration pipeline."""

from dataclasses import dataclass
import hashlib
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
from workforce_intelligence.ingestion.loader import load_ingestion_batch
from workforce_intelligence.ingestion.validator import validate_csv
from workforce_intelligence.orchestration.refresh_handoff import (
    RefreshClient,
    execute_refresh_handoff,
)
from workforce_intelligence.privacy.suppression import Cell, apply_primary_and_complementary_suppression
from workforce_intelligence.privacy.verifier import verify_no_small_cells_exposed
from workforce_intelligence.processing.classifier import SourceRow, classify_batch_records
from workforce_intelligence.publication.aggregator import build_aggregates
from workforce_intelligence.publication.publisher import publish_snapshot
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


def _find_existing_success_job(conn: Any, idempotency_key: str) -> PipelineResult | None:
    existing = conn.execute(
        text("""
            SELECT pj.job_id, pj.batch_id, ps.snapshot_id
            FROM wi_process.processing_job pj
            LEFT JOIN wi_pub.published_snapshot ps
              ON ps.job_id = pj.job_id AND ps.is_eligible_for_reporting = TRUE
            WHERE pj.idempotency_key = :ikey
              AND pj.is_forced_rerun = FALSE
              AND pj.job_status = 'SUCCESS'
            ORDER BY pj.job_id DESC
            LIMIT 1
        """),
        {"ikey": idempotency_key},
    ).fetchone()
    if existing is None:
        return None
    return PipelineResult(
        job_id=int(existing[0]),
        batch_id=int(existing[1]),
        processing_status="SKIPPED_IDEMPOTENT",
        publication_status="SKIPPED_IDEMPOTENT",
        snapshot_id=int(existing[2]) if existing[2] is not None else None,
        refresh_status="NOT_RUN",
        refresh_id=None,
    )


def _apply_privacy_gate(bundle: Any) -> None:
    """Run fail-closed privacy suppression/verification before acquiring publish lock."""
    cells = [
        Cell("vw_workforce_overview", (str(r["department"]), str(r["job_level"]), str(r["gender"]), str(r["age_band"])), int(r["headcount"]))
        for r in bundle.workforce_overview
    ]
    suppressed = apply_primary_and_complementary_suppression(cells, [])
    verify_no_small_cells_exposed(cells, suppressed)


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

    if not force_rerun:
        precheck_lock_held = False
        precheck_lease_lost = False
        acquire_lock(proc_eng, actor, "PROCESS", ttl_seconds=300)
        precheck_lock_held = True
        try:
            with proc_eng.connect() as conn:
                skipped = _find_existing_success_job(conn, idempotency_key)
                if skipped is not None:
                    return skipped
        except LeaseExpiredOrLostError:
            precheck_lease_lost = True
            raise
        finally:
            if precheck_lock_held and not precheck_lease_lost:
                release_lock(proc_eng, actor)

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
                skipped = _find_existing_success_job(conn, idempotency_key)
                if skipped is not None:
                    return skipped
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

        try:
            source_rows = [
                SourceRow(
                    source_record_id=idx + 1,
                    source_row_number=idx + 1,
                    employee_number=str(row["EmployeeNumber"]) if "EmployeeNumber" in row and pd.notna(row["EmployeeNumber"]) else None,
                    raw_payload={k: (None if pd.isna(v) else v) for k, v in row.items()},
                )
                for idx, (_, row) in enumerate(df.iterrows())
            ]
            outcomes = classify_batch_records(source_rows)
            accepted_payloads: list[dict[str, Any]] = [
                o.transformed_payload
                for o in outcomes
                if o.classification in ("ACCEPTED", "ACCEPTED_WITH_WARNING") and o.transformed_payload is not None
            ]
            with locked_write_transaction(proc_eng, actor) as conn:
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
    _apply_privacy_gate(bundle)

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
