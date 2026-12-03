import base64
import hashlib
import hmac
import json
import logging
import time
import urllib.error
import urllib.request
from typing import Optional
from uuid import UUID

from django.conf import settings
from django.core.cache import cache
from ninja.security import HttpBearer

from apps.users.models import AppUser

logger = logging.getLogger(__name__)


def _b64url_decode(data: str) -> bytes:
    padding = "=" * (-len(data) % 4)
    return base64.urlsafe_b64decode(data + padding)


def _parse_jwt_unverified(token: str) -> Optional[tuple[dict, dict, str, str]]:
    try:
        parts = token.split(".")
        if len(parts) != 3:
            return None
        header_b64, payload_b64, sig_b64 = parts
        header = json.loads(_b64url_decode(header_b64).decode("utf-8"))
        payload = json.loads(_b64url_decode(payload_b64).decode("utf-8"))
        return header, payload, f"{header_b64}.{payload_b64}", sig_b64
    except Exception:
        return None


def _normalize_claims(uid_str: str, email: str = "", phone: str = "", meta: Optional[dict] = None) -> Optional[dict]:
    try:
        uid = UUID(str(uid_str))
    except (ValueError, TypeError):
        return None
    meta = meta or {}
    return {
        "uid": uid,
        "uid_str": str(uid),
        "email": (email or "").strip().lower(),
        "phone": (phone or "").strip(),
        "full_name": str(
            meta.get("full_name") or meta.get("name") or ""
        ).strip(),
    }


def _verify_hs256_locally(token: str, signing_input: str, sig_b64: str, payload: dict) -> Optional[dict]:
    secret = getattr(settings, "SUPABASE_JWT_SECRET", "")
    if not secret:
        return None
    try:
        expected_sig = hmac.new(
            secret.encode("utf-8"),
            signing_input.encode("ascii"),
            hashlib.sha256,
        ).digest()
        actual_sig = _b64url_decode(sig_b64)
        if not hmac.compare_digest(expected_sig, actual_sig):
            return None
        return _normalize_claims(
            uid_str=payload.get("sub", ""),
            email=payload.get("email", ""),
            phone=payload.get("phone", ""),
            meta=payload.get("user_metadata"),
        )
    except Exception:
        return None


def _verify_via_supabase_api(token: str, remaining_seconds: int) -> Optional[dict]:
    supabase_url = getattr(settings, "SUPABASE_URL", "").rstrip("/")
    api_key = getattr(settings, "SUPABASE_PUBLISHABLE_KEY", "")
    if not supabase_url or not api_key:
        logger.error(
            "Faltan SUPABASE_URL o SUPABASE_PUBLISHABLE_KEY para validar tokens de Supabase Auth."
        )
        return None

    cache_key = "supabase_auth:" + hashlib.sha256(token.encode("utf-8")).hexdigest()
    cached = cache.get(cache_key)
    if cached is not None:
        return _normalize_claims(
            uid_str=cached["uid_str"],
            email=cached.get("email", ""),
            phone=cached.get("phone", ""),
            meta={"full_name": cached.get("full_name", "")},
        )

    req = urllib.request.Request(
        f"{supabase_url}/auth/v1/user",
        headers={
            "Authorization": f"Bearer {token}",
            "apikey": api_key,
        },
        method="GET",
    )
    try:
        with urllib.request.urlopen(req, timeout=6) as resp:
            if resp.status != 200:
                return None
            data = json.loads(resp.read().decode("utf-8"))
    except (urllib.error.URLError, ValueError) as exc:
        logger.warning("Validación Supabase Auth fallida: %s", exc)
        return None

    claims = _normalize_claims(
        uid_str=data.get("id", ""),
        email=data.get("email", ""),
        phone=data.get("phone", ""),
        meta=data.get("user_metadata"),
    )
    if not claims:
        return None

    ttl = min(
        int(getattr(settings, "SUPABASE_AUTH_CACHE_TTL", 60)),
        max(1, remaining_seconds),
    )
    cache.set(
        cache_key,
        {
            "uid_str": claims["uid_str"],
            "email": claims["email"],
            "phone": claims["phone"],
            "full_name": claims["full_name"],
        },
        timeout=ttl,
    )
    return claims


def verify_supabase_access_token(token: str) -> Optional[dict]:
    """
    Valida un access_token oficial de Supabase Auth:
    - Rechaza inmediatamente tokens malformados o expirados (`exp`).
    - Si el token usa HS256 y `SUPABASE_JWT_SECRET` está configurado, verifica localmente.
    - En proyectos Supabase modernos (ES256/RS256) o sin `SUPABASE_JWT_SECRET`,
      valida contra `/auth/v1/user` con caché en memoria (60s máx.).
    """
    parsed = _parse_jwt_unverified(token)
    if not parsed:
        return None
    header, payload, signing_input, sig_b64 = parsed

    now = int(time.time())
    exp = int(payload.get("exp", 0))
    if exp <= now:
        return None
    remaining = exp - now

    alg = str(header.get("alg", "")).upper()
    if alg == "HS256" and getattr(settings, "SUPABASE_JWT_SECRET", ""):
        return _verify_hs256_locally(token, signing_input, sig_b64, payload)

    return _verify_via_supabase_api(token, remaining)


class SupabaseTokenAuth(HttpBearer):
    """Devuelve los claims verificados de Supabase Auth (permite completar perfil inicial)."""

    def authenticate(self, request, token: str) -> Optional[dict]:
        return verify_supabase_access_token(token)


class SupabaseUserAuth(HttpBearer):
    """Exige un token válido de Supabase Auth Y un perfil AppUser vinculado."""

    def authenticate(self, request, token: str) -> Optional[AppUser]:
        claims = verify_supabase_access_token(token)
        if not claims:
            return None
        try:
            return AppUser.objects.select_related("driver_profile").get(
                supabase_uid=claims["uid"]
            )
        except AppUser.DoesNotExist:
            return None
