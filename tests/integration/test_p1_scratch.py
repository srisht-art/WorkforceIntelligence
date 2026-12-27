"""Integration test for P1 on workforce_intelligence_scratch (requires WI_DB_PASSWORD)."""

import os
import pytest
from workforce_intelligence.config import Settings
from workforce_intelligence.db.engine import create_service_engine
from workforce_intelligence.db.lock import acquire_lock, locked_write_transaction, make_worker_id, release_lock


@pytest.mark.skipif(not os.getenv("WI_DB_PASSWORD"), reason="WI_DB_PASSWORD not set for scratch DB")
def test_p1_scratch_lock_roundtrip():
    settings = Settings()
    assert settings.db_host == "127.0.0.1", f"Refusing non-local host: {settings.db_host}"
    assert settings.db_port == 5432, f"Refusing unexpected port: {settings.db_port}"
    assert settings.db_user == "wi_ingest_svc", f"Refusing unexpected DB role: {settings.db_user}"
    assert settings.db_name == "workforce_intelligence_scratch", f"Refusing non-scratch DB: {settings.db_name}"

    actor = make_worker_id()
    engine = create_service_engine(settings, actor_id=actor)
    acquired = False
    try:
        acquire_lock(engine, actor, "P1_TEST", ttl_seconds=60)
        acquired = True
        with locked_write_transaction(engine, actor) as conn:
            assert conn is not None
    finally:
        try:
            if acquired:
                release_lock(engine, actor)
        finally:
            engine.dispose()
