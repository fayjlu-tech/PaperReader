from fastapi import Depends, FastAPI, Header, HTTPException, Response
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel

from . import admin, auth, db, relay, usage

app = FastAPI(title="PaperReader API")

# Allow the iOS app (no preflight headache)
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)


@app.on_event("startup")
def _startup() -> None:
    db.init_db()


# ── Auth helpers ──────────────────────────────────────────────────────────────

def get_current_user_id(authorization: str | None = Header(default=None)) -> str:
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(status_code=401, detail="缺少登录凭证")
    token = authorization.removeprefix("Bearer ")
    try:
        return auth.verify_session_token(token)
    except Exception:
        raise HTTPException(status_code=401, detail="登录已失效，请重新登录")


def get_current_subscriber(user_id: str = Depends(get_current_user_id)) -> str:
    """Raises 403 if the user is not an active subscriber."""
    if not usage.is_subscriber(user_id):
        raise HTTPException(status_code=403, detail="需要订阅会员才能使用此功能")
    return user_id


# ── Auth endpoints ────────────────────────────────────────────────────────────

class AppleAuthPayload(BaseModel):
    identity_token: str


@app.post("/auth/apple")
def auth_apple(payload: AppleAuthPayload):
    try:
        user_id = auth.verify_apple_identity_token(payload.identity_token)
    except Exception as e:
        raise HTTPException(status_code=401, detail=f"Apple 登录验证失败: {e}")
    db.upsert_user(user_id)
    token = auth.create_session_token(user_id)
    return {"token": token}


class SubscriptionVerifyPayload(BaseModel):
    signed_transaction: str


@app.post("/subscription/verify")
def verify_subscription(payload: SubscriptionVerifyPayload,
                       user_id: str = Depends(get_current_user_id)):
    try:
        info = auth.verify_storekit_transaction(payload.signed_transaction)
    except Exception as e:
        raise HTTPException(status_code=400, detail=f"订阅验证失败: {e}")
    status = "active" if info.is_active else "expired"
    new_expires_at = info.expires_at.isoformat()

    # Ensure user record exists before updating subscription status
    db.upsert_user(user_id)

    previous = db.get_user(user_id)
    is_new_billing_period = (
        status == "active"
        and (previous is None or previous["subscription_expires_at"] != new_expires_at)
    )

    db.update_subscription(user_id, info.product_id, new_expires_at, status)

    if is_new_billing_period:
        # Previous voucher (if any) is presumed spent/expiring — release it
        # and hand out a fresh one for this billing period.
        db.retire_current_key(user_id)
        fresh_key = db.get_unassigned_pool_key()
        if fresh_key:
            db.assign_pool_key_to_user(user_id, fresh_key["id"])

    return {"status": status, "product_id": info.product_id,
            "expires_at": new_expires_at}


# ── Relay credentials (direct-connect voucher for subscribers) ──────────────
#
# TEMPORARY WORKAROUND, not the intended long-term design: this endpoint
# hands the *raw* vendor API key to the client so it can call rsxermu666.cn
# directly, bypassing this backend entirely. It exists only because
# paper.wenzheng-app.cn was blocked for lacking ICP备案 (see project task
# "备案通过后开启公网HTTPS") — direct-connect was the only reliable path at
# the time this was built. The blast radius of a leaked key is capped by
# design (one voucher per subscriber per billing period, ~5-6元 budget,
# 30-day expiry via POOL_KEY_VALIDITY_DAYS in db.py), which is why this is
# considered an acceptable interim risk rather than something to fix now.
# Once ICP备案 clears and paper.wenzheng-app.cn is reachable again, prefer
# retiring this endpoint and the whole subscriber_pool/DirectAIClient path in
# favor of routing every subscriber through the proxied endpoints below
# (the same model already used for the shared/BYOK-less fallback) — that
# collapses back to a single request/response-parsing implementation instead
# of the two (Swift DirectAIClient + Python MultiKeyRelay) that must be kept
# in sync today.

@app.get("/relay/credentials")
def relay_credentials(user_id: str = Depends(get_current_subscriber)):
    """Returns the relay key assigned to this subscriber for the current
    billing period, so the device can call the AI relay directly instead of
    proxying every request through this backend. 503 if the pool is out of
    stock — the app falls back to the proxied endpoints below in that case."""
    key = db.get_user_relay_key(user_id)
    if not key:
        raise HTTPException(503, detail="暂无可分配的直连额度，请稍后重试")
    return {
        "provider": key["provider"],
        "base_url": key["base_url"],
        "api_key": key["api_key"],
        "model": key["model"],
    }


# ── AI endpoints ─────────────────────────────────────────────────────────────

class TextPayload(BaseModel):
    text: str


class TranslatePayload(BaseModel):
    text: str
    target_language: str = "中文"


class AskPayload(BaseModel):
    question: str
    context: str


@app.post("/summarize")
def summarize(payload: TextPayload,
              response: Response,
              user_id: str = Depends(get_current_subscriber)):
    try:
        result, inp, out = relay.summarize(payload.text)
        db.record_usage(user_id, "summarize", input_tokens=inp, output_tokens=out)
        return {"summary": result}
    except RuntimeError as e:
        db.record_usage(user_id, "summarize", error_message=str(e))
        raise HTTPException(502, detail=str(e))
    except Exception as e:
        db.record_usage(user_id, "summarize", error_message=str(e))
        raise HTTPException(502, detail=str(e))


@app.post("/translate")
def translate(payload: TranslatePayload,
              response: Response,
              user_id: str = Depends(get_current_subscriber)):
    try:
        result, inp, out = relay.translate(payload.text, payload.target_language)
        db.record_usage(user_id, "translate", input_tokens=inp, output_tokens=out)
        return {"translation": result}
    except RuntimeError as e:
        db.record_usage(user_id, "translate", error_message=str(e))
        raise HTTPException(502, detail=str(e))
    except Exception as e:
        db.record_usage(user_id, "translate", error_message=str(e))
        raise HTTPException(502, detail=str(e))


@app.post("/ask")
def ask(payload: AskPayload,
        response: Response,
        user_id: str = Depends(get_current_subscriber)):
    try:
        result, inp, out = relay.ask(payload.question, payload.context)
        db.record_usage(user_id, "ask", input_tokens=inp, output_tokens=out)
        return {"answer": result}
    except RuntimeError as e:
        db.record_usage(user_id, "ask", error_message=str(e))
        raise HTTPException(502, detail=str(e))
    except Exception as e:
        db.record_usage(user_id, "ask", error_message=str(e))
        raise HTTPException(502, detail=str(e))


class InterpretImagePayload(BaseModel):
    image_base64: str
    mime_type: str = "image/jpeg"


@app.post("/interpret_image")
def interpret_image(payload: InterpretImagePayload,
                     response: Response,
                     user_id: str = Depends(get_current_subscriber)):
    try:
        result, inp, out = relay.interpret_image(payload.image_base64, payload.mime_type)
        db.record_usage(user_id, "interpret_image", input_tokens=inp, output_tokens=out)
        return {"interpretation": result}
    except RuntimeError as e:
        db.record_usage(user_id, "interpret_image", error_message=str(e))
        raise HTTPException(502, detail=str(e))
    except Exception as e:
        db.record_usage(user_id, "interpret_image", error_message=str(e))
        raise HTTPException(502, detail=str(e))


# ── Admin ────────────────────────────────────────────────────────────────────

app.include_router(admin.router)
