"""
Admin API — protected by ADMIN_TOKEN (set via env var or .env).
No login required; the token itself is the credential.
"""

from __future__ import annotations

import os
import secrets

import xxhash
from fastapi import APIRouter, Depends, Header, HTTPException, Request
from fastapi.responses import HTMLResponse, JSONResponse
from pydantic import BaseModel

from . import db

router = APIRouter(prefix="/admin", tags=["admin"])

ADMIN_TOKEN = os.getenv("ADMIN_TOKEN", "")
# Default fallback — will warn on startup if not set
ADMIN_TOKEN_HASH = xxhash.xxh64(ADMIN_TOKEN).hexdigest() if ADMIN_TOKEN else ""


def get_admin(authorization: str | None = Header(default=None)) -> bool:
    if not ADMIN_TOKEN:
        raise HTTPException(500, "ADMIN_TOKEN 未配置，请设置环境变量")
    token = (authorization or "").replace("Bearer ", "")
    if not secrets.compare_digest(xxhash.xxh64(token).hexdigest(), ADMIN_TOKEN_HASH):
        raise HTTPException(401, "管理 Token 无效")
    return True


# ── Request / Response models ────────────────────────────────────────────────

class APIKeyForm(BaseModel):
    id: int | None = None
    name: str
    provider: str = "openai"
    base_url: str
    api_key: str
    model: str = "gpt-4o"
    daily_limit: int = 100
    is_active: bool = True
    sort_order: int = 0
    pool_type: str = "shared"  # 'shared' (trial/proxy rotation) or 'subscriber_pool' (per-user voucher)


class ResetUsageForm(BaseModel):
    days: int = 30


# ── Pages ────────────────────────────────────────────────────────────────────

@router.get("/", response_class=HTMLResponse)
def admin_page(_: bool = Depends(get_admin)):
    with open(os.path.join(os.path.dirname(__file__), "templates", "admin.html")) as f:
        return f.read()


# ── API Keys ─────────────────────────────────────────────────────────────────

@router.get("/keys")
def list_keys(_: bool = Depends(get_admin)):
    return JSONResponse([dict(r) for r in db.get_active_api_keys()])


@router.post("/keys")
def create_or_update_key(form: APIKeyForm, _: bool = Depends(get_admin)):
    data = form.model_dump()
    data["id"] = form.id  # None = insert, int = update
    key_id = db.save_api_key(data)
    return {"id": key_id}


@router.delete("/keys/{key_id}")
def remove_key(key_id: int, _: bool = Depends(get_admin)):
    db.delete_api_key(key_id)
    return {"ok": True}


@router.post("/keys/{key_id}/toggle")
def toggle_key(key_id: int, _: bool = Depends(get_admin)):
    row = db.get_api_key(key_id)
    if not row:
        raise HTTPException(404, "Key not found")
    with db.get_conn() as conn:
        conn.execute(
            "UPDATE api_keys SET is_active = NOT is_active WHERE id = ?", (key_id,)
        )
    return {"ok": True}


@router.post("/keys/reset-daily")
def reset_all_daily(_: bool = Depends(get_admin)):
    db.reset_daily_usage()
    return {"ok": True}


# ── Stats ────────────────────────────────────────────────────────────────────

@router.get("/stats")
def get_stats(days: int = 7, _: bool = Depends(get_admin)):
    return db.get_usage_stats(days)


@router.get("/stats/today")
def today_stats(_: bool = Depends(get_admin)):
    with db.get_conn() as conn:
        rows = list(
            conn.execute(
                "SELECT action_type, COUNT(*) as calls FROM usage_records "
                "WHERE date(created_at) = date('now') GROUP BY action_type"
            )
        )
        users = conn.execute(
            "SELECT COUNT(DISTINCT user_id) as users FROM usage_records "
            "WHERE date(created_at) = date('now')"
        ).fetchone()["users"]
        keys = list(
            conn.execute(
                "SELECT name, provider, daily_used, daily_limit FROM api_keys ORDER BY sort_order"
            )
        )
    return {
        "calls": [dict(r) for r in rows],
        "unique_users": users,
        "keys": [dict(r) for r in keys],
        "available_pool_keys": db.count_available_pool_keys(),
    }


# ── Users ─────────────────────────────────────────────────────────────────────

@router.get("/users")
def list_users(limit: int = 100, _: bool = Depends(get_admin)):
    with db.get_conn() as conn:
        rows = list(
            conn.execute(
                "SELECT * FROM users ORDER BY last_seen DESC LIMIT ?", (limit,)
            )
        )
    return [dict(r) for r in rows]
