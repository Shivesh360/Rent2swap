import os
import re
import secrets
import urllib.parse
from dotenv import load_dotenv, dotenv_values

# Load environment variables from .env if present without overriding platform/OS env vars
_DOTENV_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), ".env")
load_dotenv(_DOTENV_PATH, override=False)


def _is_production_env() -> bool:
    return bool(
        os.getenv("RENDER")
        or os.getenv("FLASK_ENV", "").strip().lower() == "production"
        or os.getenv("APP_ENV", "").strip().lower() == "production"
    )


def _is_placeholder_value(val: str) -> bool:
    return (val or "").strip().lower() in ("", "hidden", "none", "null")


def _is_placeholder_db_url(raw_url: str) -> bool:
    val = (raw_url or "").strip()
    if _is_placeholder_value(val):
        return True
    normalized = (
        "postgresql://" + val[len("postgres://"):]
        if val.lower().startswith("postgres://")
        else val
    )
    try:
        parsed = urllib.parse.urlparse(normalized)
    except Exception:
        return True
    if not parsed.hostname or _is_placeholder_value(parsed.hostname):
        return True
    if parsed.username is not None and _is_placeholder_value(urllib.parse.unquote(parsed.username)):
        return True
    if parsed.password is not None and _is_placeholder_value(urllib.parse.unquote(parsed.password)):
        return True
    return False


def _is_supabase_pg_host(host: str, supabase_project_id: str) -> bool:
    h = (host or "").strip().lower()
    return bool(
        h.endswith(".supabase.co")
        or h.endswith(".supabase.com")
        or "supabase.co" in h
        or "supabase.com" in h
        or (supabase_project_id and not h)
    )


def _sanitize_db_config():
    """
    Resolve PostgreSQL database parameters strictly from environment variables.

    Priority:
      1. DATABASE_URL (primary source; parsed with urllib.parse, URL-decoding user/password
         and preserving query parameters).
      2. Individual DB_HOST, DB_PORT, DB_USER, DB_PASSWORD, DB_NAME variables (used only
         when DATABASE_URL is not provided).

    In non-production environments (e.g. local dev / preview), if an OS-level env var
    contains a redacted placeholder (such as host/user 'hidden'), safely fall back to
    the valid value in local .env if present. Valid platform env vars always take priority.

    Production safety:
      - Never auto-generates the IPv6-only direct hostname `db.<project-ref>.supabase.co`
        in production.
      - Enforces `sslmode=require` for Supabase PostgreSQL connections.
      - Never prints passwords or complete connection strings.
    """
    is_prod = _is_production_env()
    dotenv_map = {} if is_prod else (dotenv_values(_DOTENV_PATH) if os.path.isfile(_DOTENV_PATH) else {})

    def _resolve_var(key: str, is_db_url: bool = False) -> str:
        env_val = os.getenv(key, "").strip()
        is_bad = _is_placeholder_db_url(env_val) if is_db_url else _is_placeholder_value(env_val)
        if not is_bad:
            return env_val
        if not is_prod:
            file_val = (dotenv_map.get(key) or "").strip()
            file_bad = _is_placeholder_db_url(file_val) if is_db_url else _is_placeholder_value(file_val)
            if not file_bad:
                return file_val
        return ""

    supabase_project_id = _resolve_var("SUPABASE_PROJECT_ID")
    raw_supabase_url = _resolve_var("SUPABASE_URL")
    if not supabase_project_id and raw_supabase_url:
        m_url = re.search(r"https?://([a-zA-Z0-9_-]+)\.supabase\.co", raw_supabase_url)
        if m_url:
            supabase_project_id = m_url.group(1)

    raw_url = _resolve_var("DATABASE_URL", is_db_url=True)

    host = ""
    port = 5432
    user = ""
    password = ""
    name = "postgres"
    query_params = {}
    database_url = ""

    if raw_url:
        # Normalize legacy heroku/render postgres:// scheme to postgresql://
        normalized_raw = (
            "postgresql://" + raw_url[len("postgres://"):]
            if raw_url.lower().startswith("postgres://")
            else raw_url
        )
        parsed = urllib.parse.urlparse(normalized_raw)
        if parsed.scheme.lower() not in ("postgresql", "postgres") or not parsed.hostname:
            raise ValueError("Invalid DATABASE_URL format; expected postgresql://<user>:<pass>@<host>:<port>/<dbname>.")

        host = parsed.hostname.strip()
        try:
            port = parsed.port or 5432
        except ValueError:
            port = 5432
        user = urllib.parse.unquote(parsed.username) if parsed.username is not None else ""
        password = urllib.parse.unquote(parsed.password) if parsed.password is not None else ""
        raw_db_path = parsed.path.lstrip("/") if parsed.path else ""
        name = urllib.parse.unquote(raw_db_path) if raw_db_path else "postgres"
        query_params = dict(urllib.parse.parse_qsl(parsed.query, keep_blank_values=False))

        # Infer Supabase project ref (for Storage URLs) without altering the DB host
        if not supabase_project_id:
            m_direct = re.search(r"^db\.([a-zA-Z0-9_-]+)\.supabase\.co$", host, re.IGNORECASE)
            if m_direct:
                supabase_project_id = m_direct.group(1)
            elif "pooler.supabase.com" in host.lower() and "." in user:
                candidate_ref = user.split(".", 1)[1].strip()
                if re.fullmatch(r"[a-zA-Z0-9_-]+", candidate_ref):
                    supabase_project_id = candidate_ref

        # Enforce sslmode=require for Supabase PostgreSQL connections
        if _is_supabase_pg_host(host, supabase_project_id):
            existing_ssl = query_params.get("sslmode", "").strip().lower()
            if existing_ssl not in ("require", "verify-ca", "verify-full"):
                query_params["sslmode"] = "require"

        sslmode = query_params.get("sslmode", "").strip()

        # Reconstruct canonical URI with properly URL-encoded credentials & query params
        enc_user = urllib.parse.quote(user, safe="")
        enc_pass = urllib.parse.quote(password, safe="")
        enc_db = urllib.parse.quote(name, safe="")
        auth_part = f"{enc_user}:{enc_pass}@" if (user or password) else ""
        query_str = urllib.parse.urlencode(query_params)
        database_url = f"postgresql://{auth_part}{host}:{port}/{enc_db}"
        if query_str:
            database_url = f"{database_url}?{query_str}"
    else:
        raw_host = _resolve_var("DB_HOST")
        raw_user = _resolve_var("DB_USER")
        raw_password = _resolve_var("DB_PASSWORD")
        raw_name = _resolve_var("DB_NAME")
        raw_port = _resolve_var("DB_PORT")

        if not supabase_project_id and "supabase.co" in raw_host:
            m = re.search(r"db\.([a-zA-Z0-9_-]+)\.supabase\.co", raw_host)
            if m:
                supabase_project_id = m.group(1)

        if raw_host:
            host = raw_host
        elif (not is_prod) and supabase_project_id:
            # Local development convenience only; NEVER auto-generate direct IPv6 host in production
            host = f"db.{supabase_project_id}.supabase.co"
        else:
            host = ""

        user = raw_user
        password = raw_password
        name = raw_name or "postgres"

        try:
            port = int(raw_port) if raw_port and raw_port.isdigit() else 5432
        except Exception:
            port = 5432

        sslmode = os.getenv("DB_SSLMODE", "").strip()
        if _is_supabase_pg_host(host, supabase_project_id):
            if sslmode.lower() not in ("require", "verify-ca", "verify-full"):
                sslmode = "require"
        if sslmode:
            query_params["sslmode"] = sslmode

        if host and user and password:
            enc_user = urllib.parse.quote(user, safe="")
            enc_pass = urllib.parse.quote(password, safe="")
            enc_db = urllib.parse.quote(name, safe="")
            query_str = urllib.parse.urlencode(query_params)
            database_url = f"postgresql://{enc_user}:{enc_pass}@{host}:{port}/{enc_db}"
            if query_str:
                database_url = f"{database_url}?{query_str}"

    return host, port, user, password, name, supabase_project_id, database_url, sslmode, query_params


_host, _port, _user, _password, _name, _project_id, _database_url, _sslmode, _db_query_params = _sanitize_db_config()

_IS_PROD = _is_production_env()
_RAW_SECRET_KEY = os.getenv("SECRET_KEY", "").strip()
_PLACEHOLDER_SECRETS = {
    "",
    "rent-it-bro-commercial-marketplace-secret-key",
    "rent_it_bro_commercial_marketplace_secret_key_change_in_production",
    "rent_it_bro_super_secret_key_change_in_production",
    "change-me",
    "your-secret-key",
}

if _IS_PROD and _RAW_SECRET_KEY.lower() in _PLACEHOLDER_SECRETS:
    raise RuntimeError(
        "CRITICAL SECURITY ERROR: A strong SECRET_KEY environment variable is required in production."
    )

if _RAW_SECRET_KEY and _RAW_SECRET_KEY.lower() not in _PLACEHOLDER_SECRETS:
    _RESOLVED_SECRET_KEY = _RAW_SECRET_KEY
else:
    print("[Security Warning] SECRET_KEY env var missing or placeholder; using ephemeral per-process dev key.")
    _RESOLVED_SECRET_KEY = secrets.token_hex(32)

_RUNTIME_CSP = os.getenv("CSP_HEADER_VALUE", "").strip()
_APP_URL = os.getenv("APP_URL", "").strip()
_HAS_BARE_WILDCARD_CSP = bool(re.search(r"frame-ancestors[^;]*\s\*(?:\s|;|$)", _RUNTIME_CSP))
_IN_AISTUDIO_PREVIEW = (
    (not _IS_PROD)
    and bool(os.getenv("K_SERVICE"))
    and ("frame-ancestors" in _RUNTIME_CSP)
    and (not _HAS_BARE_WILDCARD_CSP)
)
_EXPLICIT_ALLOW_IFRAME = os.getenv("ALLOW_IFRAME_EMBED", "").strip().lower()
if _EXPLICIT_ALLOW_IFRAME in ("true", "1", "yes"):
    _ALLOW_IFRAME = True
    _TRUSTED_FRAME_CSP = _RUNTIME_CSP if (_IN_AISTUDIO_PREVIEW and _RUNTIME_CSP) else ""
elif _EXPLICIT_ALLOW_IFRAME in ("false", "0", "no"):
    _ALLOW_IFRAME = False
    _TRUSTED_FRAME_CSP = ""
elif _IN_AISTUDIO_PREVIEW:
    _ALLOW_IFRAME = True
    _TRUSTED_FRAME_CSP = _RUNTIME_CSP
else:
    _ALLOW_IFRAME = False
    _TRUSTED_FRAME_CSP = ""

_RAW_SAMESITE = os.getenv("SESSION_COOKIE_SAMESITE", "").strip()
if _RAW_SAMESITE:
    _SESSION_SAMESITE = _RAW_SAMESITE
elif _IN_AISTUDIO_PREVIEW and _APP_URL.startswith("https://"):
    _SESSION_SAMESITE = "None"
else:
    _SESSION_SAMESITE = "Lax"

_RAW_COOKIE_SECURE = os.getenv("SESSION_COOKIE_SECURE", "").strip().lower()
if _RAW_COOKIE_SECURE:
    _SESSION_SECURE = _RAW_COOKIE_SECURE in ("true", "1", "yes")
elif _IS_PROD or (_IN_AISTUDIO_PREVIEW and _APP_URL.startswith("https://")):
    _SESSION_SECURE = True
else:
    _SESSION_SECURE = False


class Config:
    """Application configuration loaded exclusively from environment variables."""

    IS_PRODUCTION = _IS_PROD
    SECRET_KEY = _RESOLVED_SECRET_KEY

    # Supabase PostgreSQL Database Configuration
    USE_POSTGRES = os.getenv("USE_POSTGRES", "true").strip().lower() in ("true", "1", "yes")
    SUPABASE_PROJECT_ID = _project_id
    SUPABASE_URL = (
        os.getenv("SUPABASE_URL", "").strip()
        or (f"https://{_project_id}.supabase.co" if _project_id else "")
    )
    SUPABASE_API_KEY = (
        os.getenv("SUPABASE_API_KEY", "").strip()
        or os.getenv("SUPABASE_ANON_KEY", "").strip()
    )
    SUPABASE_SERVICE_ROLE_KEY = os.getenv("SUPABASE_SERVICE_ROLE_KEY", "").strip()

    DB_HOST = _host
    DB_PORT = _port
    DB_USER = _user
    DB_PASSWORD = _password
    DB_NAME = _name
    DB_SSLMODE = _sslmode
    DB_QUERY_PARAMS = _db_query_params
    DATABASE_URL = _database_url

    if IS_PRODUCTION and USE_POSTGRES and not (DATABASE_URL and DB_HOST and DB_USER and DB_PASSWORD):
        raise RuntimeError(
            "CRITICAL SECURITY ERROR: A valid PostgreSQL DATABASE_URL (or complete DB_HOST/DB_USER/DB_PASSWORD) is required in production."
        )

    # SQLite Database Configuration (local development fallback ONLY when not in strict production PG mode)
    DATABASE_PATH = os.getenv(
        "DATABASE_PATH",
        os.path.join(os.path.dirname(os.path.abspath(__file__)), "database", "student_exchange.db"),
    )

    # Security & Deployment Settings
    ALLOW_IFRAME_EMBED = _ALLOW_IFRAME
    TRUSTED_FRAME_CSP = _TRUSTED_FRAME_CSP
    SESSION_COOKIE_SAMESITE = _SESSION_SAMESITE
    SESSION_COOKIE_SECURE = _SESSION_SECURE
    ENABLE_DEMO_SEED = os.getenv("ENABLE_DEMO_SEED", "false").strip().lower() in ("true", "1", "yes")
    CORS_ALLOWED_ORIGINS = [
        origin.strip() for origin in os.getenv("CORS_ALLOWED_ORIGINS", "").split(",") if origin.strip()
    ]

    # Uploads configuration
    BASE_DIR = os.path.dirname(os.path.abspath(__file__))
    UPLOAD_FOLDER = os.path.join(BASE_DIR, "static", "uploads")
    MAX_CONTENT_LENGTH = 30 * 1024 * 1024  # 30 MB max total payload per request
    MAX_IMAGE_FILE_SIZE = 10 * 1024 * 1024  # 10 MB max per image
    MAX_VERIFICATION_FILE_SIZE = 10 * 1024 * 1024  # 10 MB max per verification document
    MAX_LISTING_IMAGES = 8
    ALLOWED_EXTENSIONS = {"jpg", "jpeg", "png", "webp"}
