import logging
from decimal import Decimal
from math import atan2, cos, radians, sin, sqrt
from typing import List, Optional

from django.db import transaction
from django.db.models import Avg, F, Prefetch
from django.shortcuts import get_object_or_404
from django.utils import timezone
from django.utils.dateparse import parse_datetime
from ninja import NinjaAPI, Schema
from ninja.errors import HttpError

from apps.claims.models import Claim
from apps.geography.models import Canton, Community, Landmark, Municipality
from apps.rides.models import MunicipalRate, Ride, WalletTransaction
from apps.users.auth import normalize_phone
from apps.users.models import AppUser, DriverProfile, Vehicle
from apps.users.supabase_auth import SupabaseTokenAuth, SupabaseUserAuth

logger = logging.getLogger(__name__)

api = NinjaAPI(
    title="API BananaGo",
    version="2.0.0",
    description="BananaGo — Barato, rápido y sin vueltas. API autenticada con Supabase Auth (JWT), GPS libre y contabilidad de billeteras.",
)

supabase_token_auth = SupabaseTokenAuth()
supabase_user_auth = SupabaseUserAuth()

VALID_VEHICLE_TYPES = {"moto", "auto", "pickup"}
VALID_PAYMENT_METHODS = {"cash", "digital"}
SELF_SIGNUP_ROLES = {"passenger", "driver"}


# ==============================================================================
# 1. SCHEMAS (Contratos de datos JSON)
# ==============================================================================
class ProfileSyncIn(Schema):
    full_name: str
    phone: str
    role: str = "passenger"  # passenger | driver


class RideRequestIn(Schema):
    municipality_id: Optional[int] = None
    vehicle_type: str  # moto | auto | pickup
    origin_landmark_id: Optional[int] = None
    origin_lat: Optional[float] = None
    origin_lng: Optional[float] = None
    origin_address: str = ""
    origin_custom_note: str = ""
    dest_landmark_id: Optional[int] = None
    dest_lat: Optional[float] = None
    dest_lng: Optional[float] = None
    dest_address: str = ""
    dest_custom_note: str = ""
    payment_method: str = "cash"
    source_channel: str = "app_online"
    scheduled_for: Optional[str] = None
    client_request_id: Optional[str] = None


class OfflineSyncBatchIn(Schema):
    rides: List[RideRequestIn]


class RideCancelIn(Schema):
    reason: str = ""


class RideCompleteIn(Schema):
    final_fare: Optional[float] = None


class RatingIn(Schema):
    stars: int
    claim_description: Optional[str] = None


class DriverStatusIn(Schema):
    is_online: bool
    current_lat: Optional[float] = None
    current_lng: Optional[float] = None


class DriverRegisterIn(Schema):
    full_name: str = ""
    municipality_id: int
    vehicle_type: str  # moto | auto | pickup
    brand_model: str
    plate_number: str
    license_doc_url: str = ""
    circulation_card_url: str = ""


# ==============================================================================
# UTILIDADES
# ==============================================================================
def calculate_rural_distance(lat1: float, lng1: float, lat2: float, lng2: float) -> float:
    R = 6371.0
    dlat = radians(lat2 - lat1)
    dlng = radians(lng2 - lng1)
    a = sin(dlat / 2) ** 2 + cos(radians(lat1)) * cos(radians(lat2)) * sin(dlng / 2) ** 2
    a = min(1.0, max(0.0, a))
    c = 2 * atan2(sqrt(a), sqrt(1.0 - a))
    # Factor 1.35x para caminos rurales y curvas
    return round(max(1.5, R * c * 1.35), 2)


def _approved_vehicle_types(driver: DriverProfile) -> List[str]:
    return list(
        driver.vehicles.filter(is_approved=True)
        .values_list("vehicle_type", flat=True)
        .distinct()
    )


def _driver_can_accept(driver: DriverProfile) -> tuple[bool, Optional[str]]:
    if driver.approval_status != "approved":
        return False, "Conductor pendiente de aprobación"
    if not _approved_vehicle_types(driver):
        return False, "Tu vehículo aún está pendiente de aprobación por el administrador"
    if driver.wallet_balance < -driver.credit_limit:
        return (
            False,
            f"Límite de comisiones excedido (saldo ${driver.wallet_balance:.2f}). Realiza una recarga o liquidación.",
        )
    return True, None


def _serialize_user(user: AppUser) -> dict:
    driver_data = None
    if hasattr(user, "driver_profile"):
        dp = user.driver_profile
        approved_types = _approved_vehicle_types(dp)
        can_accept, block_reason = _driver_can_accept(dp)
        driver_data = {
            "approval_status": dp.approval_status,
            "is_online": dp.is_online if can_accept else False,
            "wallet_balance": float(dp.wallet_balance),
            "credit_limit": float(dp.credit_limit),
            "municipality_id": dp.municipality_id,
            "approved_vehicle_types": approved_types,
            "can_accept_rides": can_accept,
            "block_reason": block_reason,
        }

    return {
        "profile_completed": True,
        "user_id": user.id,
        "supabase_uid": str(user.supabase_uid) if user.supabase_uid else None,
        "email": user.email,
        "phone": user.phone,
        "full_name": user.full_name,
        "role": user.role,
        "rating": float(user.rating),
        "is_verified": user.is_verified,
        "driver_profile": driver_data,
    }


def _ride_origin_coords(r: Ride) -> tuple[Optional[float], Optional[float]]:
    if r.origin_lat is not None and r.origin_lng is not None:
        return r.origin_lat, r.origin_lng
    if r.origin_landmark:
        return r.origin_landmark.lat, r.origin_landmark.lng
    return None, None


def _ride_dest_coords(r: Ride) -> tuple[Optional[float], Optional[float]]:
    if r.dest_lat is not None and r.dest_lng is not None:
        return r.dest_lat, r.dest_lng
    if r.dest_landmark:
        return r.dest_landmark.lat, r.dest_landmark.lng
    return None, None


def _ride_origin_text(r: Ride, include_community: bool = False) -> str:
    if r.origin_address:
        return r.origin_address
    if r.origin_landmark:
        if include_community:
            return f"{r.origin_landmark.name} ({r.origin_landmark.community.name})"
        return r.origin_landmark.name
    lat, lng = _ride_origin_coords(r)
    if lat is not None and lng is not None:
        return f"Ubicación GPS ({lat:.5f}, {lng:.5f})"
    return "Origen sin dirección"


def _ride_dest_text(r: Ride, include_community: bool = False) -> str:
    if r.dest_address:
        return r.dest_address
    if r.dest_landmark:
        if include_community:
            return f"{r.dest_landmark.name} ({r.dest_landmark.community.name})"
        return r.dest_landmark.name
    if r.dest_custom_note:
        return r.dest_custom_note
    lat, lng = _ride_dest_coords(r)
    if lat is not None and lng is not None:
        return f"Destino GPS ({lat:.5f}, {lng:.5f})"
    return "Destino por confirmar"


def _serialize_driver_ride(r: Ride) -> dict:
    o_lat, o_lng = _ride_origin_coords(r)
    d_lat, d_lng = _ride_dest_coords(r)
    return {
        "ride_id": r.id,
        "status": r.status,
        "passenger_name": r.passenger.full_name,
        "passenger_phone": r.passenger.phone,
        "vehicle_type": r.vehicle_type,
        "origin": _ride_origin_text(r, include_community=True),
        "origin_note": r.origin_custom_note,
        "origin_lat": o_lat,
        "origin_lng": o_lng,
        "destination": _ride_dest_text(r, include_community=True),
        "dest_lat": d_lat,
        "dest_lng": d_lng,
        "estimated_fare": float(r.estimated_fare),
        "final_fare": float(r.final_fare) if r.final_fare is not None else None,
        "payment_method": r.payment_method,
        "source_channel": r.source_channel,
        "scheduled_for": r.scheduled_for.isoformat() if r.scheduled_for else None,
        "created_at": r.created_at.isoformat(),
    }


def _serialize_history_ride(r: Ride) -> dict:
    return {
        "ride_id": r.id,
        "status": r.status,
        "vehicle_type": r.vehicle_type,
        "origin": _ride_origin_text(r),
        "destination": _ride_dest_text(r),
        "estimated_fare": float(r.estimated_fare),
        "final_fare": float(r.final_fare) if r.final_fare is not None else None,
        "commission_amount": float(r.commission_amount),
        "payment_method": r.payment_method,
        "source_channel": r.source_channel,
        "driver_name": r.driver.user.full_name if r.driver else None,
        "passenger_name": r.passenger.full_name,
        "passenger_rating": r.passenger_rating,
        "cancelled_by": r.cancelled_by or None,
        "cancellation_reason": r.cancellation_reason or None,
        "scheduled_for": r.scheduled_for.isoformat() if r.scheduled_for else None,
        "created_at": r.created_at.isoformat(),
        "completed_at": r.completed_at.isoformat() if r.completed_at else None,
    }


# ==============================================================================
# 2. HEALTHCHECK Y GEOGRAFÍA (Públicos de solo lectura)
# ==============================================================================
@api.get("/health")
def health_check(request):
    return {"status": "ok", "version": api.version, "auth": "supabase"}


@api.get("/geography/municipalities")
def list_active_municipalities(request):
    munis = Municipality.objects.filter(is_active=True).select_related("department")
    return [
        {
            "id": m.id,
            "name": m.name,
            "department": m.department.name,
            "commission_percentage": float(m.commission_percentage),
        }
        for m in munis
    ]


@api.get("/geography/offline-catalog/{int:municipality_id}")
def get_offline_catalog(request, municipality_id: int):
    """
    Descarga todo el catálogo rural y tarifas de un municipio en un solo JSON
    para que Flutter lo guarde localmente y opere sin conexión permanente.
    """
    muni = get_object_or_404(
        Municipality.objects.select_related("department"),
        id=municipality_id,
        is_active=True,
    )
    rates = MunicipalRate.objects.filter(municipality=muni)
    active_communities = Community.objects.filter(is_active=True).prefetch_related("landmarks")
    cantons = Canton.objects.filter(municipality=muni, is_active=True).prefetch_related(
        Prefetch("communities", queryset=active_communities)
    )

    return {
        "municipality": {
            "id": muni.id,
            "name": muni.name,
            "department": muni.department.name,
        },
        "rates": [
            {
                "vehicle_type": r.vehicle_type,
                "base_fare": float(r.base_fare),
                "price_per_km": float(r.price_per_km),
                "rural_surcharge": float(r.rural_surcharge),
            }
            for r in rates
        ],
        "cantons": [
            {
                "id": c.id,
                "name": c.name,
                "communities": [
                    {
                        "id": com.id,
                        "name": com.name,
                        "landmarks": [
                            {
                                "id": lm.id,
                                "name": lm.name,
                                "category": lm.category,
                                "lat": lm.lat,
                                "lng": lm.lng,
                            }
                            for lm in com.landmarks.all()
                        ],
                    }
                    for com in c.communities.all()
                ],
            }
            for c in cantons
        ],
    }


# ==============================================================================
# 3. PERFIL Y SESIÓN CON SUPABASE AUTH
# ==============================================================================
@api.get("/auth/me", auth=supabase_token_auth)
def get_me(request):
    claims = request.auth
    user = (
        AppUser.objects.select_related("driver_profile")
        .filter(supabase_uid=claims["uid"])
        .first()
    )
    if not user:
        return {
            "profile_completed": False,
            "supabase_uid": claims["uid_str"],
            "email": claims["email"],
            "full_name": claims["full_name"],
            "driver_profile": None,
        }
    return _serialize_user(user)


@api.post("/auth/sync-profile", auth=supabase_token_auth)
def sync_profile(request, payload: ProfileSyncIn):
    """
    Vincula una cuenta autenticada en Supabase Auth con su perfil rural (`AppUser`),
    guardando nombre completo y teléfono (+503).
    """
    claims = request.auth
    uid = claims["uid"]
    email = claims["email"]

    full_name = payload.full_name.strip()
    phone = normalize_phone(payload.phone)
    if not full_name:
        raise HttpError(400, "El nombre completo es obligatorio.")
    if len(phone) < 8:
        raise HttpError(400, "Ingresa un número de teléfono válido (+503).")

    requested_role = payload.role if payload.role in SELF_SIGNUP_ROLES else "passenger"

    with transaction.atomic():
        user = AppUser.objects.select_for_update().filter(supabase_uid=uid).first()
        phone_owner = AppUser.objects.select_for_update().filter(phone=phone).first()

        if user:
            if phone_owner and phone_owner.id != user.id:
                raise HttpError(
                    409, "Este número de teléfono ya está vinculado a otra cuenta."
                )
            user.full_name = full_name
            user.phone = phone
            if email:
                user.email = email
            user.is_verified = True
            user.save(update_fields=["full_name", "phone", "email", "is_verified"])
        elif phone_owner:
            if phone_owner.supabase_uid and phone_owner.supabase_uid != uid:
                raise HttpError(
                    409, "Este número de teléfono ya está vinculado a otra cuenta."
                )
            # Vincula usuario legado sin supabase_uid
            phone_owner.supabase_uid = uid
            phone_owner.full_name = full_name
            if email:
                phone_owner.email = email
            phone_owner.is_verified = True
            phone_owner.save(
                update_fields=["supabase_uid", "full_name", "email", "is_verified"]
            )
            user = phone_owner
        else:
            user = AppUser.objects.create(
                supabase_uid=uid,
                email=email,
                phone=phone,
                full_name=full_name,
                role=requested_role,
                is_verified=True,
            )

    user = AppUser.objects.select_related("driver_profile").get(id=user.id)
    return _serialize_user(user)


# ==============================================================================
# 4. SOLICITUD DE VIAJES, IDEMPOTENCIA OFFLINE Y CICLO DE VIDA COMPLETO
# ==============================================================================
def _create_ride_internal(passenger: AppUser, payload: RideRequestIn) -> tuple[Ride, bool]:
    client_req_id = (payload.client_request_id or "").strip() or None
    if client_req_id:
        existing = Ride.objects.select_related("origin_landmark", "dest_landmark").filter(
            client_request_id=client_req_id
        ).first()
        if existing:
            if existing.passenger_id != passenger.id:
                raise HttpError(409, "El identificador de solicitud ya está en uso.")
            return existing, False

    if payload.vehicle_type not in VALID_VEHICLE_TYPES:
        raise HttpError(400, f"Tipo de vehículo inválido: {payload.vehicle_type}")
    if payload.payment_method not in VALID_PAYMENT_METHODS:
        raise HttpError(400, f"Método de pago inválido: {payload.payment_method}")

    if payload.municipality_id:
        muni = get_object_or_404(Municipality, id=payload.municipality_id)
    else:
        muni = Municipality.objects.filter(is_active=True).first()
        if not muni:
            raise HttpError(400, "No hay un municipio activo configurado.")

    origin = (
        get_object_or_404(Landmark, id=payload.origin_landmark_id)
        if payload.origin_landmark_id
        else None
    )
    dest = (
        get_object_or_404(Landmark, id=payload.dest_landmark_id)
        if payload.dest_landmark_id
        else None
    )

    origin_lat = payload.origin_lat if payload.origin_lat is not None else (origin.lat if origin else None)
    origin_lng = payload.origin_lng if payload.origin_lng is not None else (origin.lng if origin else None)
    if origin_lat is None or origin_lng is None:
        raise HttpError(400, "Debes indicar tu ubicación de origen (GPS o punto en el mapa).")

    dest_lat = payload.dest_lat if payload.dest_lat is not None else (dest.lat if dest else None)
    dest_lng = payload.dest_lng if payload.dest_lng is not None else (dest.lng if dest else None)

    origin_address = payload.origin_address.strip() or (origin.name if origin else f"Ubicación GPS ({origin_lat:.5f}, {origin_lng:.5f})")
    dest_address = payload.dest_address.strip() or (
        dest.name
        if dest
        else (
            payload.dest_custom_note.strip()
            or (f"Destino GPS ({dest_lat:.5f}, {dest_lng:.5f})" if dest_lat is not None and dest_lng is not None else "")
        )
    )

    scheduled_dt = None
    if payload.scheduled_for:
        scheduled_dt = parse_datetime(payload.scheduled_for)
        if scheduled_dt is None:
            raise HttpError(400, "Formato inválido para scheduled_for (usa ISO-8601).")

    rate = MunicipalRate.objects.filter(
        municipality=muni, vehicle_type=payload.vehicle_type
    ).first()
    base = float(rate.base_fare) if rate else 2.00
    per_km = float(rate.price_per_km) if rate else 0.75
    surcharge = float(rate.rural_surcharge) if rate else 0.00

    dist_km = (
        calculate_rural_distance(origin_lat, origin_lng, dest_lat, dest_lng)
        if dest_lat is not None and dest_lng is not None
        else 3.0
    )
    estimated = round(base + (dist_km * per_km) + surcharge, 2)

    ride = Ride.objects.create(
        passenger=passenger,
        municipality=muni,
        vehicle_type=payload.vehicle_type,
        origin_landmark=origin,
        origin_lat=origin_lat,
        origin_lng=origin_lng,
        origin_address=origin_address[:255],
        origin_custom_note=payload.origin_custom_note,
        dest_landmark=dest,
        dest_lat=dest_lat,
        dest_lng=dest_lng,
        dest_address=dest_address[:255],
        dest_custom_note=payload.dest_custom_note,
        client_request_id=client_req_id,
        source_channel=payload.source_channel,
        scheduled_for=scheduled_dt,
        estimated_fare=Decimal(str(estimated)),
        payment_method=payload.payment_method,
        status="requested",
    )
    return ride, True


@api.post("/rides/request", auth=supabase_user_auth)
def request_ride(request, payload: RideRequestIn):
    ride, created = _create_ride_internal(request.auth, payload)
    o_lat, o_lng = _ride_origin_coords(ride)
    d_lat, d_lng = _ride_dest_coords(ride)
    return {
        "ride_id": ride.id,
        "status": ride.status,
        "created": created,
        "estimated_fare": float(ride.estimated_fare),
        "origin": _ride_origin_text(ride),
        "origin_lat": o_lat,
        "origin_lng": o_lng,
        "destination": _ride_dest_text(ride),
        "dest_lat": d_lat,
        "dest_lng": d_lng,
    }


@api.post("/rides/sync-offline", auth=supabase_user_auth)
def sync_offline_rides(request, payload: OfflineSyncBatchIn):
    """Recibe el lote de reservas guardadas offline (idempotente mediante client_request_id)."""
    synced_ids = []
    created_count = 0
    with transaction.atomic():
        for item in payload.rides:
            item.source_channel = "app_offline_sync"
            ride, created = _create_ride_internal(request.auth, item)
            synced_ids.append(ride.id)
            if created:
                created_count += 1
    return {
        "synced_count": len(synced_ids),
        "created_count": created_count,
        "ride_ids": synced_ids,
    }


@api.get("/rides/{int:ride_id}", auth=supabase_user_auth)
def get_ride_status(request, ride_id: int):
    ride = get_object_or_404(
        Ride.objects.select_related(
            "driver__user", "origin_landmark", "dest_landmark"
        ),
        id=ride_id,
    )
    user = request.auth
    if (
        ride.passenger_id != user.id
        and ride.driver_id != user.id
        and user.role != "admin"
    ):
        raise HttpError(403, "No tienes permiso para consultar este viaje.")

    driver_info = None
    if ride.driver:
        vehicle = (
            ride.driver.vehicles.filter(is_approved=True).first()
            or ride.driver.vehicles.first()
        )
        driver_info = {
            "user_id": ride.driver.user_id,
            "full_name": ride.driver.user.full_name,
            "phone": ride.driver.user.phone,
            "rating": float(ride.driver.user.rating),
            "current_lat": ride.driver.current_lat,
            "current_lng": ride.driver.current_lng,
            "vehicle": (
                {
                    "brand_model": vehicle.brand_model,
                    "plate_number": vehicle.plate_number,
                    "vehicle_type": vehicle.vehicle_type,
                }
                if vehicle
                else None
            ),
        }

    return {
        "ride_id": ride.id,
        "status": ride.status,
        "estimated_fare": float(ride.estimated_fare),
        "final_fare": float(ride.final_fare) if ride.final_fare is not None else None,
        "payment_method": ride.payment_method,
        "origin": _ride_origin_text(ride),
        "destination": _ride_dest_text(ride),
        "cancelled_by": ride.cancelled_by or None,
        "cancellation_reason": ride.cancellation_reason or None,
        "driver": driver_info,
    }


@api.get("/passenger/rides", auth=supabase_user_auth)
def list_passenger_rides(request, status: Optional[str] = None):
    qs = Ride.objects.filter(passenger=request.auth).select_related(
        "driver__user", "origin_landmark", "dest_landmark"
    )
    if status:
        qs = qs.filter(status=status)
    return {"rides": [_serialize_history_ride(r) for r in qs.order_by("-created_at")[:50]]}


@api.post("/driver/register", auth=supabase_user_auth)
def register_driver(request, payload: DriverRegisterIn):
    if payload.vehicle_type not in VALID_VEHICLE_TYPES:
        raise HttpError(400, f"Tipo de vehículo inválido: {payload.vehicle_type}")

    plate = payload.plate_number.strip().upper()
    if not plate or not payload.brand_model.strip():
        raise HttpError(400, "Marca/modelo y número de placa son obligatorios.")

    muni = get_object_or_404(Municipality, id=payload.municipality_id)
    user = request.auth

    with transaction.atomic():
        update_fields = []
        if payload.full_name.strip():
            user.full_name = payload.full_name.strip()
            update_fields.append("full_name")
        if user.role != "driver":
            user.role = "driver"
            update_fields.append("role")
        if update_fields:
            user.save(update_fields=update_fields)

        profile, _ = DriverProfile.objects.update_or_create(
            user=user,
            defaults={"municipality": muni, "approval_status": "pending"},
        )

        existing_vehicle = Vehicle.objects.filter(plate_number=plate).first()
        if existing_vehicle and existing_vehicle.driver_id != profile.pk:
            raise HttpError(
                400, "Este número de placa ya está registrado por otro conductor."
            )

        Vehicle.objects.update_or_create(
            plate_number=plate,
            defaults={
                "driver": profile,
                "vehicle_type": payload.vehicle_type,
                "brand_model": payload.brand_model.strip(),
                "license_doc_url": payload.license_doc_url,
                "circulation_card_url": payload.circulation_card_url,
                "is_approved": False,
            },
        )
    return {
        "success": True,
        "user_id": user.id,
        "approval_status": profile.approval_status,
    }


@api.get("/driver/available-rides", auth=supabase_user_auth)
def list_available_rides(request):
    driver = DriverProfile.objects.filter(user=request.auth).first()
    if not driver:
        raise HttpError(403, "Tu cuenta no tiene perfil de conductor registrado.")

    active_ride = (
        Ride.objects.filter(driver=driver, status__in=["accepted", "in_progress"])
        .select_related(
            "passenger", "origin_landmark__community", "dest_landmark__community"
        )
        .order_by("-created_at")
        .first()
    )

    can_accept, reason = _driver_can_accept(driver)
    if not can_accept:
        return {
            "error": reason,
            "rides": [],
            "active_ride": _serialize_driver_ride(active_ride) if active_ride else None,
        }

    approved_types = _approved_vehicle_types(driver)
    rides = (
        Ride.objects.filter(
            municipality=driver.municipality,
            status="requested",
            vehicle_type__in=approved_types,
        )
        .select_related(
            "passenger", "origin_landmark__community", "dest_landmark__community"
        )
        .order_by("-created_at")
    )

    return {
        "error": None,
        "active_ride": _serialize_driver_ride(active_ride) if active_ride else None,
        "rides": [_serialize_driver_ride(r) for r in rides],
    }


@api.get("/driver/rides", auth=supabase_user_auth)
def list_driver_rides(request, status: Optional[str] = None):
    driver = DriverProfile.objects.filter(user=request.auth).first()
    if not driver:
        raise HttpError(403, "Tu cuenta no tiene perfil de conductor registrado.")

    qs = Ride.objects.filter(driver=driver).select_related(
        "passenger", "driver__user", "origin_landmark", "dest_landmark"
    )
    if status:
        qs = qs.filter(status=status)
    return {"rides": [_serialize_history_ride(r) for r in qs.order_by("-created_at")[:50]]}


@api.get("/driver/wallet", auth=supabase_user_auth)
def get_driver_wallet(request):
    driver = DriverProfile.objects.filter(user=request.auth).first()
    if not driver:
        raise HttpError(403, "Tu cuenta no tiene perfil de conductor registrado.")

    can_accept, block_reason = _driver_can_accept(driver)
    txs = WalletTransaction.objects.filter(driver=driver).order_by("-created_at")[:50]
    return {
        "wallet_balance": float(driver.wallet_balance),
        "credit_limit": float(driver.credit_limit),
        "can_accept_rides": can_accept,
        "block_reason": block_reason,
        "transactions": [
            {
                "id": t.id,
                "tx_type": t.tx_type,
                "tx_label": t.get_tx_type_display(),
                "amount": float(t.amount),
                "balance_after": float(t.balance_after),
                "ride_id": t.ride_id,
                "notes": t.notes,
                "created_at": t.created_at.isoformat(),
            }
            for t in txs
        ],
    }


@api.post("/driver/status", auth=supabase_user_auth)
def update_driver_status(request, payload: DriverStatusIn):
    driver = DriverProfile.objects.filter(user=request.auth).first()
    if not driver:
        raise HttpError(403, "Tu cuenta no tiene perfil de conductor registrado.")

    if payload.is_online:
        can_accept, reason = _driver_can_accept(driver)
        if not can_accept:
            if driver.is_online:
                driver.is_online = False
                driver.save(update_fields=["is_online"])
            raise HttpError(
                403,
                reason or "No puedes conectarte hasta que tu perfil y vehículo sean aprobados.",
            )

    update_fields = ["is_online"]
    driver.is_online = payload.is_online
    if payload.current_lat is not None and payload.current_lng is not None:
        driver.current_lat = payload.current_lat
        driver.current_lng = payload.current_lng
        update_fields.extend(["current_lat", "current_lng"])
    driver.save(update_fields=update_fields)
    return {
        "success": True,
        "is_online": driver.is_online,
        "current_lat": driver.current_lat,
        "current_lng": driver.current_lng,
    }


@api.post("/rides/{int:ride_id}/accept", auth=supabase_user_auth)
def accept_ride(request, ride_id: int):
    driver = DriverProfile.objects.filter(user=request.auth).first()
    if not driver:
        raise HttpError(403, "Solo conductores registrados pueden aceptar viajes.")

    can_accept, reason = _driver_can_accept(driver)
    if not can_accept:
        raise HttpError(403, reason or "Conductor no habilitado para aceptar viajes.")

    approved_types = set(_approved_vehicle_types(driver))

    with transaction.atomic():
        ride = get_object_or_404(Ride.objects.select_for_update(), id=ride_id)
        if ride.status != "requested":
            return {
                "success": False,
                "message": "Este viaje ya fue tomado o cancelado.",
            }
        if ride.municipality_id != driver.municipality_id:
            raise HttpError(403, "Este viaje pertenece a otro municipio.")
        if ride.vehicle_type not in approved_types:
            raise HttpError(
                403,
                f"No tienes un vehículo aprobado de tipo '{ride.vehicle_type}'.",
            )

        ride.driver = driver
        ride.status = "accepted"
        ride.accepted_at = timezone.now()
        ride.save(update_fields=["driver", "status", "accepted_at"])
    return {"success": True, "ride_id": ride.id, "status": ride.status}


@api.post("/rides/{int:ride_id}/start", auth=supabase_user_auth)
def start_ride(request, ride_id: int):
    with transaction.atomic():
        ride = get_object_or_404(Ride.objects.select_for_update(), id=ride_id)
        if ride.driver_id != request.auth.id:
            raise HttpError(
                403, "Solo el conductor asignado puede iniciar este viaje."
            )
        if ride.status != "accepted":
            raise HttpError(
                400, f"No se puede iniciar un viaje en estado '{ride.status}'."
            )

        ride.status = "in_progress"
        ride.started_at = timezone.now()
        ride.save(update_fields=["status", "started_at"])
    return {
        "success": True,
        "ride_id": ride.id,
        "status": ride.status,
        "started_at": ride.started_at.isoformat(),
    }


@api.post("/rides/{int:ride_id}/cancel", auth=supabase_user_auth)
def cancel_ride(request, ride_id: int, payload: RideCancelIn):
    with transaction.atomic():
        ride = get_object_or_404(Ride.objects.select_for_update(), id=ride_id)
        user = request.auth
        if ride.passenger_id == user.id:
            actor = "passenger"
            allowed_states = ("requested", "accepted")
        elif ride.driver_id == user.id:
            actor = "driver"
            allowed_states = ("accepted",)
        elif user.role == "admin":
            actor = "system"
            allowed_states = ("requested", "accepted", "in_progress")
        else:
            raise HttpError(403, "No tienes permiso para cancelar este viaje.")

        if ride.status not in allowed_states:
            raise HttpError(
                400, f"No se puede cancelar un viaje en estado '{ride.status}'."
            )

        ride.status = "cancelled"
        ride.cancelled_by = actor
        ride.cancellation_reason = payload.reason.strip()[:255]
        ride.cancelled_at = timezone.now()
        ride.save(
            update_fields=[
                "status",
                "cancelled_by",
                "cancellation_reason",
                "cancelled_at",
            ]
        )
    return {
        "success": True,
        "ride_id": ride.id,
        "status": ride.status,
        "cancelled_by": ride.cancelled_by,
    }


@api.post("/rides/{int:ride_id}/complete", auth=supabase_user_auth)
def complete_ride(request, ride_id: int, payload: RideCompleteIn):
    with transaction.atomic():
        ride = get_object_or_404(
            Ride.objects.select_for_update(of=("self",)).select_related(
                "municipality", "driver"
            ),
            id=ride_id,
        )
        if ride.driver_id != request.auth.id:
            raise HttpError(
                403, "Solo el conductor asignado puede completar este viaje."
            )
        if ride.status not in ("accepted", "in_progress"):
            raise HttpError(
                400, f"No se puede completar un viaje en estado '{ride.status}'."
            )

        final_amount = (
            Decimal(str(payload.final_fare))
            if payload.final_fare is not None
            else ride.estimated_fare
        )
        if final_amount < Decimal("0.00"):
            raise HttpError(400, "La tarifa final no puede ser negativa.")

        comm_pct = ride.municipality.commission_percentage / Decimal("100.0")
        commission = round(final_amount * comm_pct, 2)
        driver_net = final_amount - commission
        now = timezone.now()

        ride.final_fare = final_amount
        ride.commission_amount = commission
        ride.status = "completed"
        if ride.started_at is None:
            ride.started_at = now
        ride.completed_at = now
        ride.save(
            update_fields=[
                "final_fare",
                "commission_amount",
                "status",
                "started_at",
                "completed_at",
            ]
        )

        if ride.payment_method == "cash":
            wallet_delta = -commission
            tx_type = "ride_cash_commission"
            notes = f"Comisión {ride.municipality.commission_percentage}% viaje #{ride.id} (Efectivo)"
        else:
            wallet_delta = driver_net
            tx_type = "ride_digital_earning"
            notes = f"Ganancia neta viaje #{ride.id} (Digital)"

        DriverProfile.objects.filter(pk=ride.driver_id).update(
            wallet_balance=F("wallet_balance") + wallet_delta
        )
        ride.driver.refresh_from_db(fields=["wallet_balance"])

        WalletTransaction.objects.create(
            driver=ride.driver,
            ride=ride,
            tx_type=tx_type,
            amount=wallet_delta,
            balance_after=ride.driver.wallet_balance,
            notes=notes,
        )

    return {
        "success": True,
        "payment_method": ride.payment_method,
        "final_fare": float(final_amount),
        "commission": float(commission),
        "driver_net_earning": float(driver_net),
        "wallet_delta": float(wallet_delta),
        "wallet_balance": float(ride.driver.wallet_balance),
    }


@api.post("/rides/{int:ride_id}/rate", auth=supabase_user_auth)
def rate_ride(request, ride_id: int, payload: RatingIn):
    ride = get_object_or_404(Ride.objects.select_related("driver__user"), id=ride_id)
    if ride.passenger_id != request.auth.id:
        raise HttpError(403, "Solo el pasajero de este viaje puede calificarlo.")

    ride.passenger_rating = max(1, min(5, payload.stars))
    ride.save(update_fields=["passenger_rating"])

    if ride.driver:
        avg_rating = Ride.objects.filter(
            driver=ride.driver, passenger_rating__isnull=False
        ).aggregate(avg=Avg("passenger_rating"))["avg"]
        if avg_rating is not None:
            ride.driver.user.rating = Decimal(str(round(avg_rating, 2)))
            ride.driver.user.save(update_fields=["rating"])

    if payload.claim_description and payload.claim_description.strip():
        Claim.objects.create(
            ride=ride,
            reported_by=ride.passenger,
            description=payload.claim_description.strip(),
        )
    return {"success": True}
