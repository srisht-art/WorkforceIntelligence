"""Environment-based configuration (no hardcoded credentials)."""

from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_prefix="WI_", env_file=".env", extra="ignore")

    db_host: str = "127.0.0.1"
    db_port: int = 5432
    db_name: str = "workforce_intelligence_scratch"
    db_user: str = "wi_ingest_svc"
    db_password: str = ""
    proc_db_user: str = "wi_process_svc"
    proc_db_password: str = ""
    pub_db_user: str = "wi_pub_svc"
    pub_db_password: str = ""

    def for_role(self, db_user: str, db_password: str = "") -> "Settings":
        pwd = db_password or self.db_password
        return self.model_copy(update={"db_user": db_user, "db_password": pwd})
    lock_ttl_seconds: int = 300
