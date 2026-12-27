"""P2-6 Stage 3: CLI entrypoint (python -m workforce_intelligence.cli)."""

import argparse
import json
import logging
from pathlib import Path
import sys

from workforce_intelligence.config import Settings
from workforce_intelligence.db.engine import create_service_engine
from workforce_intelligence.db.lock import LeaseExpiredOrLostError, LockBusyError, make_worker_id
from workforce_intelligence.orchestration.pipeline import (
    EscalationRequiredError,
    PipelineResult,
    run_pipeline,
)
from workforce_intelligence.orchestration.refresh_handoff import StubRefreshClient

logger = logging.getLogger("workforce_intelligence.cli")


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="python -m workforce_intelligence.cli",
        description="Run Workforce Intelligence ingestion, privacy, publication, and refresh handoff.",
    )
    parser.add_argument("--csv", required=True, type=Path, help="Path to input HR CSV file.")
    parser.add_argument("--semantic-model-id", default="wi-hr-analytics-stub", help="Target semantic model ID.")
    parser.add_argument("--force-rerun", action="store_true", help="Force rerun even if idempotency_key succeeded.")
    return parser


def _format_result(res: PipelineResult) -> str:
    return json.dumps(
        {
            "job_id": res.job_id,
            "batch_id": res.batch_id,
            "processing_status": res.processing_status,
            "publication_status": res.publication_status,
            "snapshot_id": res.snapshot_id,
            "refresh_status": res.refresh_status,
            "refresh_id": res.refresh_id,
        }
    )


def main(argv: list[str] | None = None) -> int:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")
    parser = _build_parser()
    args = parser.parse_args(argv)

    if not args.csv.exists() or not args.csv.is_file():
        print(f"Error: CSV file not found: {args.csv}", file=sys.stderr)
        return 2
    if not args.semantic_model_id or not args.semantic_model_id.strip():
        print("Error: --semantic-model-id must be non-empty", file=sys.stderr)
        return 2

    actor = make_worker_id()
    try:
        settings = Settings()
        ingest_engine = create_service_engine(settings, actor_id=actor)
        proc_settings = settings.for_role(settings.proc_db_user, settings.proc_db_password)
        pub_settings = settings.for_role(settings.pub_db_user, settings.pub_db_password)
        proc_engine = create_service_engine(proc_settings, actor_id=actor)
        pub_engine = create_service_engine(pub_settings, actor_id=actor)
    except Exception as exc:
        print(f"Configuration error: {type(exc).__name__}", file=sys.stderr)
        return 2

    try:
        res = run_pipeline(
            ingest_engine,
            lambda: create_service_engine(pub_settings, actor_id=make_worker_id()),
            args.csv,
            actor,
            semantic_model_id=args.semantic_model_id,
            refresh_client=StubRefreshClient(),
            force_rerun=args.force_rerun,
            proc_engine=proc_engine,
            pub_engine=pub_engine,
        )
        print(_format_result(res))
        if res.publication_status in ("ROLLED_BACK", "ESCALATED"):
            return 1
        return 0
    except (EscalationRequiredError, LockBusyError, LeaseExpiredOrLostError) as exc:
        logger.error("Pipeline halted (%s): %s", type(exc).__name__, exc)
        return 1
    except Exception as exc:
        logger.error("Pipeline failed (%s)", type(exc).__name__)
        return 1
    finally:
        ingest_engine.dispose()
        proc_engine.dispose()
        pub_engine.dispose()


if __name__ == "__main__":
    raise SystemExit(main())
