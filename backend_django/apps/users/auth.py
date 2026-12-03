import base64
import hashlib
import hmac
import json
import logging
import secrets
import time
import urllib.error
import urllib.request
from typing import Optional

from django.conf import settings
from django.db import transaction
from django.utils import timezone
from ninja.security import HttpBearer

from apps.users.models import AppUser, RefreshToken

logger = logging.getLogger(__name__)


def _b64url_encode(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def _b64url_decode(data: str) -> bytes:
    padding = "=" * (-len(data) % 4)
    return base64.urlsafe_b64decode(data + padding)


def _jwt_secret() -> bytes:
    return getattr(settings, "JWT_SECRET_KEY", settings.SECRET_KEY).encode("utf-8")


def _encode_jwt(payload: dict) -> str:
    header = {"alg": "HS256", "typ": "JWT"}
    header_b64 = _b64url_encode(
        json.dumps(header, separators=(",", ":"), sort_keys=True).encode("utf-8")
    )
    payload_b64 = _b64url_encode(
        json.dumps(payload, separators=(",", ":"), sort_keys=True).encode("utf-8")
    )
    signing_input = f"{header_b64}.{payload_b64}".encode("ascii")
    signature = hmac.new(_jwt_secret(), signing_input, hashlib.sha256).digest()
    return f"{header_b64}.{payload_b64}.{_b64url_encode(signature)}"


def decode_jwt(token: str, expected_type: str = "access") -> Optional[dict]:
    try:
        parts = token.split(".")
        if len(parts) != 3:
            return None
        header_b64, payload_b64, sig_b64 = parts
        signing_input = f"{header_b64}.{payload_b64}".encode("ascii")
        expected_sig = hmac.new(_jwt_secret(), signing_input, hashlib.sha256).digest()
        actual_sig = _b64url_decode(sig_b64)
        if not hmac.compare_digest(expected_sig, actual_sig):
            return None

        payload = json.loads(_b64url_decode(payload_b64).decode("utf-8"))
        if payload.get("type") != expected_type:
            return None
        if int(payload.get("exp", 0)) < int(time.time()):
            return None
        return payload
    except Exception:
        return None


def create_token_pair(user: AppUser) -> dict:
    now = int(time.time())
    access_ttl = getattr(settings, "JWT_ACCESS_TTL_SECONDS", 60 * 60 * 24)
    refresh_ttl = getattr(settings, "JWT_REFRESH_TTL_SECONDS", 60 * 60 * 24 * 30)
    jti = secrets.token_hex(16)

    RefreshToken.objects.create(
        user=user,
        jti=jti,
        expires_at=timezone.now() + timezone.timedelta(seconds=refresh_ttl),
    )

    access_payload = {
        "sub": str(user.id),
        "phone": user.phone,
        "role": user.role,
        "type": "access",
        "iat": now,
        "exp": now + access_ttl,
    }
    refresh_payload = {
        "sub": str(user.id),
        "type": "refresh",
        "jti": jti,
        "iat": now,
        "exp": now + refresh_ttl,
    }
    return {
        "access_token": _encode_jwt(access_payload),
        "refresh_token": _encode_jwt(refresh_payload),
        "token_type": "Bearer",
        "expires_in": access_ttl,
    }


def rotate_refresh_token(raw_refresh_token: str) -> Optional[tuple[AppUser, dict]]:
    """
    Rotación de un solo uso para refresh tokens:
    - Si el jti no existe o está expirado -> None.
    - Si el jti ya fue revocado (posible robo/reuso de token) -> revoca todas
      las sesiones activas del usuario y retorna None.
    - Si es válido -> marca el jti anterior como revocado y emite un par nuevo.
    """
    decoded = decode_jwt(raw_refresh_token, expected_type="refresh")
    if not decoded or "jti" not in decoded:
        return None

    jti = str(decoded["jti"])
    with transaction.atomic():
        token_record = (
            RefreshToken.objects.select_for_update(of=("self",))
            .select_related("user__driver_profile")
            .filter(jti=jti)
            .first()
        )
        if not token_record:
            return None
        if token_record.is_revoked:
            # Detección de reuso: revocamos todas las sesiones del usuario por seguridad
            RefreshToken.objects.filter(
                user=token_record.user, is_revoked=False
            ).update(is_revoked=True)
            logger.warning(
                "Reuso detectado de refresh token revocado para usuario %s; todas las sesiones revocadas.",
                token_record.user_id,
            )
            return None
        if token_record.expires_at < timezone.now():
            token_record.is_revoked = True
            token_record.save(update_fields=["is_revoked"])
            return None

        token_record.is_revoked = True
        token_record.save(update_fields=["is_revoked"])
        tokens = create_token_pair(token_record.user)
        return token_record.user, tokens


def revoke_user_refresh_tokens(
    user: AppUser, raw_refresh_token: Optional[str] = None, all_devices: bool = False
) -> int:
    if all_devices or not raw_refresh_token:
        return RefreshToken.objects.filter(user=user, is_revoked=False).update(
            is_revoked=True
        )
    decoded = decode_jwt(raw_refresh_token, expected_type="refresh")
    if not decoded or "jti" not in decoded:
        return 0
    return RefreshToken.objects.filter(
        user=user, jti=str(decoded["jti"]), is_revoked=False
    ).update(is_revoked=True)


def generate_otp_code() -> str:
    return f"{secrets.randbelow(1_000_000):06d}"


def hash_otp_code(phone: str, code: str) -> str:
    msg = f"{phone}:{code}".encode("utf-8")
    return hmac.new(_jwt_secret(), msg, hashlib.sha256).hexdigest()


def verify_otp_hash(phone: str, code: str, expected_hash: str) -> bool:
    computed = hash_otp_code(phone, code)
    return hmac.compare_digest(computed, expected_hash)


def normalize_phone(raw: str) -> str:
    trimmed = raw.strip()
    if not trimmed:
        return ""
    if trimmed.startswith("+"):
        return trimmed
    return f"+503 {trimmed}"


def get_client_ip(request) -> Optional[str]:
    xff = request.META.get("HTTP_X_FORWARDED_FOR")
    if xff:
        return xff.split(",")[0].strip()
    return request.META.get("REMOTE_ADDR")


def deliver_otp(phone: str, code: str) -> bool:
    """
    Entrega el código OTP según `OTP_PROVIDER`:
    - `console` (solo permitido en DEBUG=True): registra el código en log de desarrollo.
    - `whatsapp_cloud`: envía mensaje vía Meta WhatsApp Cloud API.
    Retorna False si el proveedor no está configurado en producción.
    """
    provider = getattr(settings, "OTP_PROVIDER", "").strip().lower()
    if provider == "console" and settings.DEBUG:
        logger.warning("[DEV OTP] Teléfono: %s -> Código: %s", phone, code)
        return True

    if provider == "whatsapp_cloud":
        token = getattr(settings, "WHATSAPP_CLOUD_TOKEN", "")
        phone_id = getattr(settings, "WHATSAPP_PHONE_NUMBER_ID", "")
        if not token or not phone_id:
            logger.error("WHATSAPP_CLOUD_TOKEN o WHATSAPP_PHONE_NUMBER_ID faltantes.")
            return False
        digits = "".join(ch for ch in phone if ch.isdigit())
        url = f"https://graph.facebook.com/v20.0/{phone_id}/messages"
        body = json.dumps({
            "messaging_product": "whatsapp",
            "to": digits,
            "type": "text",
            "text": {
                "body": f"Tu código de verificación de Red de Transporte Rural es: {code}. Expira en 5 minutos."
            },
        }).encode("utf-8")
        req = urllib.request.Request(
            url,
            data=body,
            headers={
                "Authorization": f"Bearer {token}",
                "Content-Type": "application/json",
            },
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=8) as resp:
                return 200 <= resp.status < 300
        except urllib.error.URLError as exc:
            logger.error("Error enviando OTP por WhatsApp Cloud API: %s", exc)
            return False

    return False


class JWTAuth(HttpBearer):
    def authenticate(self, request, token: str) -> Optional[AppUser]:
        payload = decode_jwt(token, expected_type="access")
        if not payload:
            return None
        try:
            user_id = int(payload["sub"])
            return AppUser.objects.select_related("driver_profile").get(id=user_id)
        except (KeyError, ValueError, AppUser.DoesNotExist):
            return None


def otp_expiry_timestamp():
    ttl = getattr(settings, "OTP_TTL_SECONDS", 300)
    return timezone.now() + timezone.timedelta(seconds=ttl)
