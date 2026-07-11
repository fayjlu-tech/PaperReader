"""Subscription gate — AI features require an active subscription, no trial."""

from __future__ import annotations

from . import db


def is_subscriber(user_id: str) -> bool:
    user = db.get_user(user_id)
    if user is None:
        return False
    return user["subscription_status"] == "active"
