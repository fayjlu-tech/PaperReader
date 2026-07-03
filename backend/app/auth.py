import os
from datetime import datetime, timedelta, timezone

import jwt
from appstoreserverlibrary.models.Environment import Environment
from appstoreserverlibrary.signed_data_verifier import SignedDataVerifier, VerificationException
from jwt import PyJWKClient

from . import config

APPLE_JWKS_URL = "https://appleid.apple.com/auth/keys"
APPLE_ISSUER = "https://appleid.apple.com"

_APPLE_CERTS_DIR = os.path.join(os.path.dirname(__file__), "apple_certs")
_root_certificates = []
if os.path.isdir(_APPLE_CERTS_DIR):
    for fname in os.listdir(_APPLE_CERTS_DIR):
        with open(os.path.join(_APPLE_CERTS_DIR, fname), "rb") as f:
            _root_certificates.append(f.read())

# SANDBOX during development/TestFlight; switch to Environment.PRODUCTION once
# the app is live on the App Store (sandbox-signed transactions are rejected
# by a verifier configured for PRODUCTION, and vice versa).
_signed_data_verifier = SignedDataVerifier(
    root_certificates=_root_certificates,
    enable_online_checks=True,
    environment=Environment.SANDBOX,
    bundle_id=config.APPLE_BUNDLE_ID,
)

# PyJWKClient caches Apple's public keys internally and re-fetches on a
# cache miss (e.g. Apple rotates keys) — no manual cache management needed.
_apple_jwks_client = PyJWKClient(APPLE_JWKS_URL)


def verify_apple_identity_token(identity_token: str) -> str:
    """Verifies a Sign in with Apple identityToken against Apple's public
    keys (signature, audience == our bundle id, issuer, expiry). Returns the
    stable per-app user identifier (`sub`) on success, raises on any failure.
    """
    signing_key = _apple_jwks_client.get_signing_key_from_jwt(identity_token)
    payload = jwt.decode(
        identity_token,
        signing_key.key,
        algorithms=["RS256"],
        audience=config.APPLE_BUNDLE_ID,
        issuer=APPLE_ISSUER,
    )
    return payload["sub"]


def create_session_token(user_id: str) -> str:
    """Self-signed session token (not looked up in a DB on each request) —
    fine at this scale; revocation just means rotating SESSION_JWT_SECRET."""
    now = datetime.now(timezone.utc)
    payload = {
        "sub": user_id,
        "iat": now,
        "exp": now + timedelta(days=config.SESSION_TOKEN_DAYS),
    }
    return jwt.encode(payload, config.SESSION_JWT_SECRET, algorithm="HS256")


def verify_session_token(token: str) -> str:
    """Returns the user_id encoded in a valid session token, raises if
    invalid/expired/wrongly signed."""
    payload = jwt.decode(token, config.SESSION_JWT_SECRET, algorithms=["HS256"])
    return payload["sub"]


class SubscriptionInfo:
    def __init__(self, product_id: str, expires_at: datetime, is_active: bool):
        self.product_id = product_id
        self.expires_at = expires_at
        self.is_active = is_active


def verify_storekit_transaction(signed_transaction: str) -> SubscriptionInfo:
    """Verifies a StoreKit 2 transaction's JWS signature (Apple's root certs,
    no App Store Server API key needed for this — that key is only required
    for calling Apple's REST APIs, not for verifying client-furnished JWS
    payloads) and extracts subscription status. Raises VerificationException
    on a forged/tampered/wrong-bundle-id/expired-cert transaction.
    """
    payload = _signed_data_verifier.verify_and_decode_signed_transaction(signed_transaction)
    if payload.revocationDate is not None:
        # refunded or revoked by Apple (e.g. family sharing removed) — never active
        expires_at = datetime.fromtimestamp(payload.revocationDate / 1000, tz=timezone.utc)
        return SubscriptionInfo(payload.productId, expires_at, is_active=False)

    expires_at = datetime.fromtimestamp(payload.expiresDate / 1000, tz=timezone.utc)
    is_active = expires_at > datetime.now(timezone.utc)
    return SubscriptionInfo(payload.productId, expires_at, is_active=is_active)
