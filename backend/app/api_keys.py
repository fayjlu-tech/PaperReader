"""
Multi-key relay: rotates through active API keys, respects per-key daily limits,
and falls back gracefully when a key is exhausted or rate-limited.
"""

from __future__ import annotations

import os
import time
from dataclasses import dataclass
from datetime import datetime, timezone

import httpx

from . import config, db


@dataclass
class APIKeyInfo:
    id: int
    name: str
    provider: str
    base_url: str
    api_key: str
    model: str
    daily_limit: int
    daily_used: int
    is_active: bool


class MultiKeyRelay:
    """
    Manages a pool of API keys and dispatches requests round-robin,
    skipping keys that have hit their daily limit or are rate-limited.
    """

    def __init__(self) -> None:
        self._keys: list[APIKeyInfo] = []
        self._index = 0
        self._refresh_keys()

    def _refresh_keys(self) -> None:
        rows = db.get_active_api_keys()
        self._keys = [
            APIKeyInfo(
                id=r["id"],
                name=r["name"],
                provider=r["provider"],
                base_url=r["base_url"],
                api_key=r["api_key"],
                model=r["model"],
                daily_limit=r["daily_limit"],
                daily_used=r["daily_used"],
                is_active=bool(r["is_active"]),
            )
            for r in rows
        ]
        # Prune exhausted keys from this run's candidate list
        self._candidates = [k for k in self._keys if k.daily_used < k.daily_limit]
        self._index = 0

    def call(self, messages: list[dict], operation: str = "default") -> dict:
        """
        Call the AI relay with one of the available keys.
        Returns the parsed JSON response on success.
        Raises RuntimeError if all keys fail.
        """
        errors: list[str] = []

        # Try up to 3 full cycles through available keys
        for _ in range(len(self._candidates) * 3 + 1):
            if not self._candidates:
                self._refresh_keys()

            if not self._candidates:
                raise RuntimeError("没有可用的 API Key，请联系管理员添加配额")

            key = self._candidates[self._index % len(self._candidates)]
            self._index += 1

            try:
                resp = self._do_request(key, messages)
                db.mark_api_key_used(key.id)
                return resp
            except RateLimitError:
                errors.append(f"[{key.name}] 触发限流，跳过")
                self._remove_candidate(key)
            except httpx.HTTPStatusError as e:
                if e.response.status_code == 429:
                    errors.append(f"[{key.name}] 429 Rate Limit，跳过")
                    self._remove_candidate(key)
                elif e.response.status_code in (401, 403):
                    errors.append(f"[{key.name}] 认证失败 ({e.response.status_code})，禁用")
                    self._disable_key(key.id)
                    self._remove_candidate(key)
                else:
                    errors.append(f"[{key.name}] HTTP {e.response.status_code}: {e.response.text[:100]}")
            except httpx.TimeoutException:
                errors.append(f"[{key.name}] 请求超时")
            except Exception as e:
                errors.append(f"[{key.name}] {e}")

        raise RuntimeError(f"所有 API Key 均失败:\n" + "\n".join(errors[-5:]))

    def _do_request(self, key: APIKeyInfo, messages: list[dict]) -> dict:
        """Make the actual HTTP call for a given key."""
        headers = {
            "Authorization": f"Bearer {key.api_key}",
            "Content-Type": "application/json",
        }

        if key.provider == "openai":
            # OpenAI-compatible /v1/responses endpoint (used by Codex/miaomiaocode)
            # Top-level input items must be full message objects per the
            # standard Responses API schema (bare input_text items are rejected
            # by strict providers even though some lenient ones accept them).
            payload = {
                "model": key.model,
                "input": [{"type": "message", "role": "user", "content": messages}],
            }
            url = f"{key.base_url.rstrip('/')}/v1/responses"
        elif key.provider == "openai-chat":
            # Standard OpenAI /v1/chat/completions
            has_image = any(isinstance(m, dict) and m.get("type") == "input_image" for m in messages)
            if has_image:
                # Vision call: pack text + image into a single multi-part user message.
                parts = []
                for m in messages:
                    if not isinstance(m, dict):
                        continue
                    if m.get("type") == "input_text":
                        parts.append({"type": "text", "text": m["text"]})
                    elif m.get("type") == "input_image":
                        parts.append({"type": "image_url", "image_url": {"url": m["image_url"]}})
                chat_messages = [{"role": "user", "content": parts}]
            else:
                # Flatten messages: extract text from role+content
                chat_messages = []
                for m in messages:
                    if isinstance(m, dict):
                        if m.get("type") == "input_text":
                            chat_messages.append({"role": "user", "content": m["text"]})
                        else:
                            chat_messages.append({"role": m.get("role", "user"), "content": m.get("content", "")})
                    else:
                        chat_messages.append(m)
            # Build payload with speed optimizations
            payload = {
                "model": key.model,
                "messages": chat_messages,
            }
            # Add reasoning_effort for Codex API to speed up responses
            if "gpt-5" in key.model.lower() or "gpt4" in key.model.lower():
                payload["reasoning_effort"] = "low"
            # Don't set max_tokens on Codex - it may be ignored or slow down responses
            # Codex models handle output length via instructions
            url = f"{key.base_url.rstrip('/')}/v1/chat/completions"
        elif key.provider == "anthropic":
            # Anthropic /v1/messages
            system_text = ""
            user_text = ""
            for m in messages:
                if isinstance(m, dict):
                    if m.get("type") == "input_text":
                        if not user_text:
                            user_text = m["text"]
                        else:
                            user_text += "\n" + m["text"]
                    elif m.get("role") == "system":
                        system_text = m.get("content", "")
            payload = {
                "model": key.model,
                "max_tokens": 4096,
                "messages": [{"role": "user", "content": user_text}],
            }
            if system_text:
                payload["system"] = system_text
            headers["x-api-key"] = key.api_key
            headers["anthropic-version"] = "2023-06-01"
            url = f"{key.base_url.rstrip('/')}/v1/messages"
        else:
            raise ValueError(f"Unknown provider: {key.provider}")

        resp = httpx.post(url, headers=headers, json=payload, timeout=120)
        resp.raise_for_status()
        return resp.json()

    def _remove_candidate(self, key: APIKeyInfo) -> None:
        try:
            self._candidates.remove(key)
        except ValueError:
            pass

    def _disable_key(self, key_id: int) -> None:
        with db.get_conn() as conn:
            conn.execute("UPDATE api_keys SET is_active = 0 WHERE id = ?", (key_id,))


class RateLimitError(Exception):
    pass


# Singleton instance — lazily initialised on first call
_relay: MultiKeyRelay | None = None


def get_relay() -> MultiKeyRelay:
    global _relay
    if _relay is None:
        _relay = MultiKeyRelay()
    return _relay
