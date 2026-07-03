import sqlite3
from contextlib import contextmanager

from . import config

SCHEMA = """
CREATE TABLE IF NOT EXISTS users (
    id TEXT PRIMARY KEY,
    created_at TEXT NOT NULL DEFAULT (datetime('now')),
    subscription_product_id TEXT,
    subscription_expires_at TEXT,
    subscription_status TEXT NOT NULL DEFAULT 'none',
    last_seen TEXT NOT NULL DEFAULT (datetime('now'))
);
"""


def init_db() -> None:
    with get_conn() as conn:
        conn.executescript(SCHEMA)


@contextmanager
def get_conn():
    conn = sqlite3.connect(config.DB_PATH)
    conn.execute("PRAGMA journal_mode=WAL")
    conn.row_factory = sqlite3.Row
    try:
        yield conn
        conn.commit()
    finally:
        conn.close()


def upsert_user(user_id: str) -> None:
    with get_conn() as conn:
        conn.execute(
            """
            INSERT INTO users (id) VALUES (?)
            ON CONFLICT(id) DO UPDATE SET last_seen = datetime('now')
            """,
            (user_id,),
        )


def get_user(user_id: str) -> sqlite3.Row | None:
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
