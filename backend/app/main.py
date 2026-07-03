from fastapi import Depends, FastAPI, Header, HTTPException
from pydantic import BaseModel

from . import auth, db, relay

app = FastAPI(title="PaperReader API")


@app.on_event("startup")
def _startup() -> None:
    db.init_db()


def get_current_user_id(authorization: str | None = Header(default=None)) -> str:
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(status_code=401, detail="缺少登录凭证")
    token = authorization.removeprefix("Bearer ")
    try:
        return auth.verify_session_token(token)
    except Exception:
        raise HTTPException(status_code=401, detail="登录已失效，请重新登录")


def get_current_subscriber(user_id: str = Depends(get_current_user_id)) -> str:
    user = db.get_user(user_id)
    if user is None or user["subscription_status"] != "active":
        raise HTTPException(status_code=403, detail="需要订阅会员才能使用此功能")
    return user_id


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
def verify_subscription(payload: SubscriptionVerifyPayload, user_id: str = Depends(get_current_user_id)):
    try:
        info = auth.verify_storekit_transaction(payload.signed_transaction)
    except Exception as e:
        raise HTTPException(status_code=400, detail=f"订阅验证失败: {e}")
    status = "active" if info.is_active else "expired"
    db.update_subscription(user_id, info.product_id, info.expires_at.isoformat(), status)
    return {"status": status, "product_id": info.product_id, "expires_at": info.expires_at.isoformat()}


class TextPayload(BaseModel):
    text: str


@app.post("/summarize")
def summarize(payload: TextPayload, user_id: str = Depends(get_current_subscriber)):
    try:
        return {"result": relay.summarize(payload.text)}
    except Exception as e:
        raise HTTPException(status_code=502, detail=str(e))


class TranslatePayload(BaseModel):
    text: str
    target_language: str = "中文"


@app.post("/translate")
def translate(payload: TranslatePayload, user_id: str = Depends(get_current_subscriber)):
    try:
        return {"result": relay.translate(payload.text, payload.target_language)}
    except Exception as e:
        raise HTTPException(status_code=502, detail=str(e))


class AskPayload(BaseModel):
    question: str
    context: str


@app.post("/ask")
def ask(payload: AskPayload, user_id: str = Depends(get_current_subscriber)):
    try:
        return {"result": relay.ask(payload.question, payload.context)}
    except Exception as e:
        raise HTTPException(status_code=502, detail=str(e))
