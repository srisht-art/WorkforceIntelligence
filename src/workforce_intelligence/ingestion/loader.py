"""Ingestion batch and source_record loader using locked_write_transaction."""

import hashlib
import json
from pathlib import Path
import pandas as pd
from typing import Any
from sqlalchemy import text
from sqlalchemy.engine import Engine

from workforce_intelligence.db.lock import locked_write_transaction


def load_ingestion_batch(
    engine: Engine,
    actor: str,
    file_path: Path,
    checksum: str,
    df: pd.DataFrame,
) -> int:
    file_size = file_path.stat().st_size
    with locked_write_transaction(engine, actor) as conn:
        batch_id = conn.execute(
            text("""
                INSERT INTO wi_ingest.ingestion_batch
                    (source_filename, source_checksum_sha256, file_size_bytes, record_count_raw, ingested_by)
                VALUES (:fn, :cs, :sz, :cnt, :by)
                RETURNING batch_id
            """),
            {"fn": file_path.name, "cs": checksum, "sz": file_size, "cnt": len(df), "by": actor},
        ).scalar_one()

        for idx, row in df.iterrows():
            payload_dict = {k: (None if pd.isna(v) else v) for k, v in row.to_dict().items()}
            payload_json = json.dumps(payload_dict, sort_keys=True, ensure_ascii=False, separators=(",", ":"))
            row_hash = hashlib.sha256(payload_json.encode("utf-8")).hexdigest()
            emp_num = None if payload_dict.get("EmployeeNumber") is None else str(payload_dict["EmployeeNumber"])
            conn.execute(
                text("""
                    INSERT INTO wi_ingest.source_record
                        (batch_id, source_row_number, employee_number, raw_payload, row_hash_sha256)
                    VALUES (:bid, :rn, :emp, CAST(:payload AS jsonb), :rh)
                """),
                {"bid": batch_id, "rn": int(idx) + 1, "emp": emp_num, "payload": payload_json, "rh": row_hash},
            )
    return int(batch_id)

def load_source_rows(engine: Engine, batch_id: int) -> list[dict[str, Any]]:
    """Load persisted source records with their actual database-generated IDs."""
    with engine.connect() as conn:
        rows = conn.execute(
            text("""
                SELECT
                    source_record_id,
                    source_row_number,
                    employee_number,
                    raw_payload
                FROM wi_ingest.source_record
                WHERE batch_id = :batch_id
                ORDER BY source_row_number
            """),
            {"batch_id": batch_id},
        ).mappings().all()

    if not rows:
        raise ValueError(
            f"No source records found for ingestion batch_id={batch_id}"
        )

    source_rows: list[dict[str, Any]] = []

    for row in rows:
        payload = row["raw_payload"]

        if isinstance(payload, str):
            payload = json.loads(payload)

        if not isinstance(payload, dict):
            raise TypeError(
                f"Invalid raw_payload for source_record_id="
                f"{row['source_record_id']}"
            )

        source_rows.append({
            "source_record_id": int(row["source_record_id"]),
            "source_row_number": int(row["source_row_number"]),
            "employee_number": (
                None if row["employee_number"] is None
                else str(row["employee_number"])
            ),
            "raw_payload": payload,
        })

    return source_rows
