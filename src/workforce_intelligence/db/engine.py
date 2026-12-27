"""SQLAlchemy engine factory with PostgreSQL session application_name mapping."""

from sqlalchemy import create_engine, event
from sqlalchemy.engine import Engine
from urllib.parse import quote_plus

from workforce_intelligence.config import Settings


def build_db_url(settings: Settings, role: str | None = None, password: str | None = None) -> str:
    user = role or settings.db_user
    raw_pw = password if password is not None else settings.db_password
    if not raw_pw or not raw_pw.strip():
        raise ValueError("WI_DB_PASSWORD is required and cannot be empty")
    pw = quote_plus(raw_pw)
    return f"postgresql+psycopg://{user}:{pw}@{settings.db_host}:{settings.db_port}/{settings.db_name}"


def create_service_engine(settings: Settings, actor_id: str, role: str | None = None, password: str | None = None) -> Engine:
    engine = create_engine(build_db_url(settings, role=role, password=password), pool_pre_ping=True)

    @event.listens_for(engine, "connect")
    def _set_app_name(dbapi_conn, _connection_record):
        with dbapi_conn.cursor() as cur:
            cur.execute("SELECT set_config('application_name', %s, false)", (actor_id,))

    return engine
