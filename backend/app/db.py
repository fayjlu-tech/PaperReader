import os
from contextlib import contextmanager

from . import config

# One-shot voucher keys are valid for this many days from assignment
# (assigned_at is used as an approximation of first-use/activation time).
POOL_KEY_VALIDITY_DAYS = 30

SCHEMA = """
CREATE TABLE IF NOT EXISTS users (
    id TEXT PRIMARY KEY,
    created_at TEXT NOT NULL DEFAULT (datetime('now')),
    subscription_product_id TEXT,
    subscription_expires_at TEXT,
    subscription_status TEXT NOT NULL DEFAULT 'none',
    last_seen TEXT NOT NULL DEFAULT (datetime('now')),
    current_relay_key_id INTEGER
);

CREATE TABLE IF NOT EXISTS api_keys (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL,
    provider TEXT NOT NULL DEFAULT 'openai',
    base_url TEXT NOT NULL,
    api_key TEXT NOT NULL,
    model TEXT NOT NULL DEFAULT 'gpt-4o',
    daily_limit INTEGER NOT NULL DEFAULT 100,
    daily_used INTEGER NOT NULL DEFAULT 0,
    last_used_at TEXT,
    is_active INTEGER NOT NULL DEFAULT 1,
    created_at TEXT NOT NULL DEFAULT (datetime('now')),
    sort_order INTEGER NOT NULL DEFAULT 0,
    pool_type TEXT NOT NULL DEFAULT 'shared',
    assigned_user_id TEXT,
    assigned_at TEXT,
    retired INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS usage_records (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    user_id TEXT NOT NULL,
    action_type TEXT NOT NULL,
    input_tokens INTEGER DEFAULT 0,
    output_tokens INTEGER DEFAULT 0,
    api_key_id INTEGER,
    error_message TEXT,
    created_at TEXT NOT NULL DEFAULT (datetime('now')),
    FOREIGN KEY (user_id) REFERENCES users(id),
    FOREIGN KEY (api_key_id) REFERENCES api_keys(id)
);

CREATE INDEX IF NOT EXISTS idx_usage_user ON usage_records(user_id);
CREATE INDEX IF NOT EXISTS idx_usage_date ON usage_records(created_at);
"""


def _migrate(conn) -> None:
    """Add columns to pre-existing tables that predate this schema revision."""
    existing_user_cols = {r["name"] for r in conn.execute("PRAGMA table_info(users)")}
    if "current_relay_key_id" not in existing_user_cols:
        conn.execute("ALTER TABLE users ADD COLUMN current_relay_key_id INTEGER")

    existing_key_cols = {r["name"] for r in conn.execute("PRAGMA table_info(api_keys)")}
    if "pool_type" not in existing_key_cols:
        conn.execute("ALTER TABLE api_keys ADD COLUMN pool_type TEXT NOT NULL DEFAULT 'shared'")
    if "assigned_user_id" not in existing_key_cols:
        conn.execute("ALTER TABLE api_keys ADD COLUMN assigned_user_id TEXT")
    if "assigned_at" not in existing_key_cols:
        conn.execute("ALTER TABLE api_keys ADD COLUMN assigned_at TEXT")
    if "retired" not in existing_key_cols:
        conn.execute("ALTER TABLE api_keys ADD COLUMN retired INTEGER NOT NULL DEFAULT 0")


def init_db() -> None:
    with get_conn() as conn:
        conn.executescript(SCHEMA)
        _migrate(conn)
        # Insert default API key if none exist
        row = conn.execute("SELECT COUNT(*) as c FROM api_keys").fetchone()
        if row["c"] == 0:
            conn.execute(
                """
                INSERT INTO api_keys (name, provider, base_url, api_key, model, daily_limit, sort_order)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    "默认 (miaomiaocode)",
                    "openai",
                    "https://codex.miaomiaocode.com",
                    os.getenv("RELAY_API_KEY", ""),
                    "gpt-5.4",
                    1000,
                    0,
                ),
            )


@contextmanager
def get_conn():
    conn = __import__("sqlite3").connect(config.DB_PATH)
    conn.execute("PRAGMA journal_mode=WAL")
    conn.row_factory = __import__("sqlite3").Row
    try:
        yield conn
        conn.commit()
    finally:
        conn.close()


# ── Users ────────────────────────────────────────────────────────────────────

def upsert_user(user_id: str) -> None:
    with get_conn() as conn:
        conn.execute(
            """
            INSERT INTO users (id) VALUES (?)
            ON CONFLICT(id) DO UPDATE SET last_seen = datetime('now')
            """,
            (user_id,),
        )


def get_user(user_id: str) -> "sqlite3.Row | None":
    with get_conn() as conn:
        return conn.execute("SELECT * FROM users WHERE id = ?", (user_id,)).fetchone()


def update_subscription(user_id: str, product_id: str, expires_at: str, status: str) -> None:
    with get_conn() as conn:
        conn.execute(
            """
            UPDATE users
            SET subscription_product_id = ?, subscription_expires_at = ?, subscription_status = ?
            WHERE id = ?
            """,
            (product_id, expires_at, status, user_id),
        )


# ── API Keys ─────────────────────────────────────────────────────────────────

def get_active_api_keys() -> list["sqlite3.Row"]:
    """Keys for the shared trial/proxy rotation pool only — excludes keys
    that have been carved out and assigned to a specific subscriber."""
    with get_conn() as conn:
        return list(
            conn.execute(
                "SELECT * FROM api_keys WHERE is_active = 1 AND pool_type = 'shared' "
                "ORDER BY sort_order ASC, id ASC"
            )
        )


def get_api_key(id: int) -> "sqlite3.Row | None":
    with get_conn() as conn:
        return conn.execute("SELECT * FROM api_keys WHERE id = ?", (id,)).fetchone()


def save_api_key(data: dict) -> int:
    with get_conn() as conn:
        if data.get("id"):
            conn.execute(
                """
                UPDATE api_keys SET name=?, provider=?, base_url=?, api_key=?, model=?,
                daily_limit=?, is_active=?, sort_order=?, pool_type=? WHERE id=?
                """,
                (
                    data["name"],
                    data["provider"],
                    data["base_url"],
                    data["api_key"],
                    data["model"],
                    data.get("daily_limit", 100),
                    data.get("is_active", 1),
                    data.get("sort_order", 0),
                    data.get("pool_type", "shared"),
                    data["id"],
                ),
            )
            return data["id"]
        else:
            cur = conn.execute(
                """
                INSERT INTO api_keys (name, provider, base_url, api_key, model, daily_limit, is_active, sort_order, pool_type)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    data["name"],
                    data["provider"],
                    data["base_url"],
                    data["api_key"],
                    data["model"],
                    data.get("daily_limit", 100),
                    data.get("is_active", 1),
                    data.get("sort_order", 0),
                    data.get("pool_type", "shared"),
                ),
            )
            return cur.lastrowid


def delete_api_key(id: int) -> None:
    with get_conn() as conn:
        conn.execute("DELETE FROM api_keys WHERE id = ?", (id,))


def mark_api_key_used(id: int) -> None:
    with get_conn() as conn:
        conn.execute(
            "UPDATE api_keys SET daily_used = daily_used + 1, last_used_at = datetime('now') WHERE id = ?",
            (id,),
        )


def reset_daily_usage() -> None:
    """Called by cron/scheduler to reset all keys' daily_used counters."""
    with get_conn() as conn:
        conn.execute("UPDATE api_keys SET daily_used = 0")


# ── Usage Records ─────────────────────────────────────────────────────────────

def record_usage(
    user_id: str,
    action_type: str,
    api_key_id: int | None = None,
    input_tokens: int = 0,
    output_tokens: int = 0,
    error_message: str | None = None,
) -> None:
    with get_conn() as conn:
        conn.execute(
            """
            INSERT INTO usage_records (user_id, action_type, api_key_id, input_tokens, output_tokens, error_message)
            VALUES (?, ?, ?, ?, ?, ?)
            """,
            (user_id, action_type, api_key_id, input_tokens, output_tokens, error_message),
        )


def get_usage_stats(days: int = 7) -> dict:
    with get_conn() as conn:
        total = conn.execute(
            """
            SELECT COUNT(*) as c, SUM(input_tokens) as it, SUM(output_tokens) as ot
            FROM usage_records
            WHERE created_at >= datetime('now', ?)
            """,
            (f"-{days} days",),
        ).fetchone()

        by_action = list(
            conn.execute(
                """
                SELECT action_type, COUNT(*) as c
                FROM usage_records
                WHERE created_at >= datetime('now', ?)
                GROUP BY action_type
                """,
                (f"-{days} days",),
            )
        )

        by_key = list(
            conn.execute(
                """
                SELECT k.name, k.provider, COUNT(*) as calls
                FROM usage_records r
                JOIN api_keys k ON r.api_key_id = k.id
                WHERE r.created_at >= datetime('now', ?) AND r.api_key_id IS NOT NULL
                GROUP BY k.id
                """,
                (f"-{days} days",),
            )
        )

        top_users = list(
            conn.execute(
                """
                SELECT user_id, COUNT(*) as calls
                FROM usage_records
                WHERE created_at >= datetime('now', ?)
                GROUP BY user_id
                ORDER BY calls DESC
                LIMIT 20
                """,
                (f"-{days} days",),
            )
        )

        return {
            "total_calls": total["c"] or 0,
            "total_input_tokens": total["it"] or 0,
            "total_output_tokens": total["ot"] or 0,
            "by_action": [dict(r) for r in by_action],
            "by_key": [dict(r) for r in by_key],
            "top_users": [dict(r) for r in top_users],
        }


# ── Subscriber relay-key pool ──────────────────────────────────────────────
# One-shot "voucher" keys (fixed token budget + 1-month window starting on
# first use) minted manually on the relay platform and stocked here. Each
# billing period a subscriber gets exactly one, never shared across users.

def get_unassigned_pool_key() -> "sqlite3.Row | None":
    with get_conn() as conn:
        return conn.execute(
            """
            SELECT * FROM api_keys
            WHERE pool_type = 'subscriber_pool' AND assigned_user_id IS NULL
              AND retired = 0 AND is_active = 1
            ORDER BY id ASC LIMIT 1
            """
        ).fetchone()


def assign_pool_key_to_user(user_id: str, api_key_id: int) -> None:
    with get_conn() as conn:
        conn.execute(
            "UPDATE api_keys SET assigned_user_id = ?, assigned_at = datetime('now') WHERE id = ?",
            (user_id, api_key_id),
        )
        conn.execute(
            "UPDATE users SET current_relay_key_id = ? WHERE id = ?",
            (api_key_id, user_id),
        )


def retire_current_key(user_id: str) -> None:
    """Releases the caller's current relay-key assignment (called when a new
    billing period starts, since the old voucher is presumed spent/expiring).
    The row is kept (retired=1) for audit history rather than deleted."""
    with get_conn() as conn:
        user = conn.execute("SELECT current_relay_key_id FROM users WHERE id = ?", (user_id,)).fetchone()
        if user and user["current_relay_key_id"]:
            conn.execute(
                "UPDATE api_keys SET retired = 1, assigned_user_id = NULL WHERE id = ?",
                (user["current_relay_key_id"],),
            )
        conn.execute("UPDATE users SET current_relay_key_id = NULL WHERE id = ?", (user_id,))


def get_user_relay_key(user_id: str) -> "sqlite3.Row | None":
    """Returns the caller's current voucher, retiring and dropping it first
    if its validity window (from assigned_at) has elapsed — so an expired
    voucher is never re-served as "current", even if its token budget on
    the relay platform hasn't run out yet."""
    with get_conn() as conn:
        key = conn.execute(
            """
            SELECT k.* FROM api_keys k
            JOIN users u ON u.current_relay_key_id = k.id
            WHERE u.id = ? AND k.retired = 0 AND k.is_active = 1
            """,
            (user_id,),
        ).fetchone()
        if key is None:
            return None

        expired = conn.execute(
            "SELECT (julianday('now') - julianday(?)) > ? AS expired",
            (key["assigned_at"], POOL_KEY_VALIDITY_DAYS),
        ).fetchone()["expired"]
        if expired:
            conn.execute(
                "UPDATE api_keys SET retired = 1, assigned_user_id = NULL WHERE id = ?",
                (key["id"],),
            )
            conn.execute(
                "UPDATE users SET current_relay_key_id = NULL WHERE id = ?", (user_id,)
            )
            return None

        return key


def count_available_pool_keys() -> int:
    with get_conn() as conn:
        row = conn.execute(
            """
            SELECT COUNT(*) as c FROM api_keys
            WHERE pool_type = 'subscriber_pool' AND assigned_user_id IS NULL
              AND retired = 0 AND is_active = 1
            """
        ).fetchone()
        return row["c"]
