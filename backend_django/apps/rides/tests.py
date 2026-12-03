import base64
import hashlib
import hmac
import json
import time
import uuid
from decimal import Decimal

from django.test import Client, TestCase, override_settings

from apps.claims.models import Claim
from apps.geography.models import Canton, Community, Department, Landmark, Municipality
from apps.rides.models import MunicipalRate, Ride, WalletTransaction
from apps.users.models import AppUser, DriverProfile, Vehicle

TEST_SUPABASE_JWT_SECRET = "test-supabase-jwt-secret-0123456789abcdef0123456789abcdef"


def _make_supabase_jwt(
    uid: str,
    email: str,
    full_name: str = "",
    exp_offset: int = 3600,
    secret: str = TEST_SUPABASE_JWT_SECRET,
) -> str:
    def b64(data: bytes) -> str:
        return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")

    header = b64(json.dumps({"alg": "HS256", "typ": "JWT"}).encode("utf-8"))
    payload = b64(
        json.dumps({
            "sub": uid,
            "email": email,
            "aud": "authenticated",
            "role": "authenticated",
            "user_metadata": {"full_name": full_name},
            "exp": int(time.time()) + exp_offset,
        }).encode("utf-8")
    )
    signing_input = f"{header}.{payload}".encode("ascii")
    sig = b64(hmac.new(secret.encode("utf-8"), signing_input, hashlib.sha256).digest())
    return f"{header}.{payload}.{sig}"


@override_settings(DEBUG=True, SUPABASE_JWT_SECRET=TEST_SUPABASE_JWT_SECRET)
class RuralTransportSupabaseAuthAPITests(TestCase):
    def setUp(self):
        self.client = Client()
        self.dept = Department.objects.create(name="San Miguel")
        self.muni = Municipality.objects.create(
            department=self.dept,
            name="San Miguel",
            commission_percentage=Decimal("15.00"),
            is_active=True,
        )
        self.canton = Canton.objects.create(municipality=self.muni, name="Hato Nuevo")
        self.comm = Community.objects.create(canton=self.canton, name="Caserío El Centro")
        self.lm1 = Landmark.objects.create(
            community=self.comm,
            name="Iglesia Central",
            category="iglesia",
            lat=13.5042,
            lng=-88.1585,
        )
        self.lm2 = Landmark.objects.create(
            community=self.comm,
            name="Parque Central",
            category="cancha",
            lat=13.4833,
            lng=-88.1833,
        )
        self.rate = MunicipalRate.objects.create(
            municipality=self.muni,
            vehicle_type="auto",
            base_fare=Decimal("2.50"),
            price_per_km=Decimal("0.80"),
            rural_surcharge=Decimal("0.50"),
        )

    def _auth_header(self, token: str) -> dict:
        return {"HTTP_AUTHORIZATION": f"Bearer {token}"}

    def _create_supabase_user(
        self, email: str, phone: str, full_name: str, role: str = "passenger"
    ) -> tuple[str, dict, dict]:
        uid = str(uuid.uuid4())
        token = _make_supabase_jwt(uid=uid, email=email, full_name=full_name)
        hdr = self._auth_header(token)

        # Before syncing profile, /auth/me returns profile_completed=False
        me_before = self.client.get("/api/auth/me", **hdr)
        self.assertEqual(me_before.status_code, 200)
        self.assertFalse(me_before.json()["profile_completed"])

        sync = self.client.post(
            "/api/auth/sync-profile",
            data=json.dumps({
                "full_name": full_name,
                "phone": phone,
                "role": role,
            }),
            content_type="application/json",
            **hdr,
        )
        self.assertEqual(sync.status_code, 200)
        return uid, hdr, sync.json()

    def _register_and_approve_driver(
        self, email: str, phone: str, name: str, vehicle_type: str, plate: str
    ):
        uid, hdr, user_data = self._create_supabase_user(email, phone, name, "driver")
        reg = self.client.post(
            "/api/driver/register",
            data=json.dumps({
                "full_name": name,
                "municipality_id": self.muni.id,
                "vehicle_type": vehicle_type,
                "brand_model": "Toyota Corolla",
                "plate_number": plate,
                "license_doc_url": f"driver_docs/{uid}/lic.jpg",
                "circulation_card_url": f"driver_docs/{uid}/card.jpg",
            }),
            content_type="application/json",
            **hdr,
        )
        self.assertEqual(reg.status_code, 200)
        driver_id = user_data["user_id"]
        DriverProfile.objects.filter(user_id=driver_id).update(approval_status="approved")
        Vehicle.objects.filter(driver_id=driver_id).update(is_approved=True)
        return uid, hdr, driver_id

    def test_health_and_public_geography(self):
        health = self.client.get("/api/health")
        self.assertEqual(health.status_code, 200)
        self.assertEqual(health.json()["auth"], "supabase")

        res = self.client.get("/api/geography/municipalities")
        self.assertEqual(res.status_code, 200)
        self.assertEqual(res.json()[0]["name"], "San Miguel")

        cat_res = self.client.get(f"/api/geography/offline-catalog/{self.muni.id}")
        self.assertEqual(cat_res.status_code, 200)
        self.assertEqual(len(cat_res.json()["cantons"][0]["communities"][0]["landmarks"]), 2)

    def test_supabase_token_security_and_profile_conflicts(self):
        # Missing, invalid, wrong-signature, and expired tokens -> 401
        self.assertEqual(self.client.get("/api/auth/me").status_code, 401)
        self.assertEqual(
            self.client.get("/api/auth/me", **self._auth_header("not.a.jwt")).status_code,
            401,
        )
        bad_sig = _make_supabase_jwt(
            str(uuid.uuid4()), "x@test.com", secret="wrong-secret"
        )
        self.assertEqual(
            self.client.get("/api/auth/me", **self._auth_header(bad_sig)).status_code,
            401,
        )
        expired = _make_supabase_jwt(str(uuid.uuid4()), "x@test.com", exp_offset=-10)
        self.assertEqual(
            self.client.get("/api/auth/me", **self._auth_header(expired)).status_code,
            401,
        )

        # Self-promotion to admin is blocked; role defaults to passenger
        _, hdr1, user1 = self._create_supabase_user(
            "maria@rural.sv", "7845-9921", "María Pérez", role="admin"
        )
        self.assertEqual(user1["role"], "passenger")
        self.assertEqual(user1["email"], "maria@rural.sv")

        # Another Supabase UID cannot hijack María's phone number -> 409
        uid2 = str(uuid.uuid4())
        hdr2 = self._auth_header(_make_supabase_jwt(uid2, "intruso@rural.sv"))
        conflict = self.client.post(
            "/api/auth/sync-profile",
            data=json.dumps({"full_name": "Intruso", "phone": "7845-9921"}),
            content_type="application/json",
            **hdr2,
        )
        self.assertEqual(conflict.status_code, 409)

        # User without synced profile cannot access operational ride routes -> 401
        no_profile = self.client.get("/api/passenger/rides", **hdr2)
        self.assertEqual(no_profile.status_code, 401)

    def test_cash_vs_digital_accounting_and_state_machine(self):
        _, p_hdr, _ = self._create_supabase_user(
            "ana@rural.sv", "+503 7845-9921", "Ana Gómez", "passenger"
        )
        _, d_hdr, driver_id = self._register_and_approve_driver(
            "carlos@rural.sv", "+503 7554-1122", "Carlos López", "auto", "P-123-456"
        )
        _, moto_hdr, _ = self._register_and_approve_driver(
            "moto@rural.sv", "+503 7666-0001", "Moto Driver", "moto", "M-999-111"
        )

        # 1. Cash ride ($10.00 -> commission $1.50 deducted -> wallet -$1.50)
        cash_res = self.client.post(
            "/api/rides/request",
            data=json.dumps({
                "municipality_id": self.muni.id,
                "vehicle_type": "auto",
                "origin_landmark_id": self.lm1.id,
                "dest_landmark_id": self.lm2.id,
                "payment_method": "cash",
            }),
            content_type="application/json",
            **p_hdr,
        )
        self.assertEqual(cash_res.status_code, 200)
        cash_id = cash_res.json()["ride_id"]

        # Moto driver doesn't see auto rides & gets 403 on accept
        self.assertEqual(
            len(self.client.get("/api/driver/available-rides", **moto_hdr).json()["rides"]),
            0,
        )
        self.assertEqual(
            self.client.post(f"/api/rides/{cash_id}/accept", **moto_hdr).status_code,
            403,
        )

        # Auto driver accepts, starts, and completes cash ride
        self.assertEqual(self.client.post(f"/api/rides/{cash_id}/accept", **d_hdr).status_code, 200)
        self.assertEqual(
            self.client.post(f"/api/rides/{cash_id}/start", **d_hdr).json()["status"],
            "in_progress",
        )

        comp_cash = self.client.post(
            f"/api/rides/{cash_id}/complete",
            data=json.dumps({"final_fare": 10.0}),
            content_type="application/json",
            **d_hdr,
        )
        self.assertEqual(comp_cash.status_code, 200)
        self.assertEqual(comp_cash.json()["wallet_delta"], -1.5)
        self.assertEqual(comp_cash.json()["wallet_balance"], -1.5)

        # 2. Digital ride ($10.00 -> driver net +$8.50 credited -> wallet +$7.00)
        dig_res = self.client.post(
            "/api/rides/request",
            data=json.dumps({
                "municipality_id": self.muni.id,
                "vehicle_type": "auto",
                "origin_landmark_id": self.lm1.id,
                "dest_landmark_id": self.lm2.id,
                "payment_method": "digital",
            }),
            content_type="application/json",
            **p_hdr,
        )
        dig_id = dig_res.json()["ride_id"]
        self.client.post(f"/api/rides/{dig_id}/accept", **d_hdr)
        comp_dig = self.client.post(
            f"/api/rides/{dig_id}/complete",
            data=json.dumps({"final_fare": 10.0}),
            content_type="application/json",
            **d_hdr,
        )
        self.assertEqual(comp_dig.status_code, 200)
        self.assertEqual(comp_dig.json()["wallet_balance"], 7.0)

        # Wallet ledger & history
        wallet = self.client.get("/api/driver/wallet", **d_hdr).json()
        self.assertEqual(len(wallet["transactions"]), 2)
        self.assertEqual(WalletTransaction.objects.filter(driver_id=driver_id).count(), 2)
        self.assertEqual(len(self.client.get("/api/passenger/rides", **p_hdr).json()["rides"]), 2)
        self.assertEqual(len(self.client.get("/api/driver/rides", **d_hdr).json()["rides"]), 2)

        # Rating & claim
        self.assertEqual(
            self.client.post(
                f"/api/rides/{dig_id}/rate",
                data=json.dumps({"stars": 5, "claim_description": "Excelente"}),
                content_type="application/json",
                **p_hdr,
            ).status_code,
            200,
        )
        self.assertEqual(AppUser.objects.get(id=driver_id).rating, Decimal("5.00"))
        self.assertEqual(Claim.objects.filter(ride_id=dig_id).count(), 1)

    def test_cancel_credit_limit_and_offline_idempotency(self):
        _, p_hdr, _ = self._create_supabase_user(
            "rosa@rural.sv", "+503 7111-2222", "Rosa", "passenger"
        )
        _, d_hdr, driver_id = self._register_and_approve_driver(
            "pedro@rural.sv", "+503 7222-3333", "Pedro", "auto", "P-555-777"
        )

        req = self.client.post(
            "/api/rides/request",
            data=json.dumps({
                "municipality_id": self.muni.id,
                "vehicle_type": "auto",
                "origin_landmark_id": self.lm1.id,
                "dest_landmark_id": self.lm2.id,
            }),
            content_type="application/json",
            **p_hdr,
        )
        ride_id = req.json()["ride_id"]
        cancel = self.client.post(
            f"/api/rides/{ride_id}/cancel",
            data=json.dumps({"reason": "Cambio de plan"}),
            content_type="application/json",
            **p_hdr,
        )
        self.assertEqual(cancel.status_code, 200)
        self.assertEqual(cancel.json()["cancelled_by"], "passenger")

        # Credit limit blocks driver
        DriverProfile.objects.filter(user_id=driver_id).update(
            wallet_balance=Decimal("-12.00"), credit_limit=Decimal("10.00")
        )
        avail = self.client.get("/api/driver/available-rides", **d_hdr).json()
        self.assertIsNotNone(avail["error"])

        # Offline sync idempotency
        batch = {
            "rides": [
                {
                    "client_request_id": "offline-uuid-001",
                    "municipality_id": self.muni.id,
                    "vehicle_type": "auto",
                    "origin_landmark_id": self.lm1.id,
                    "dest_landmark_id": self.lm2.id,
                }
            ]
        }
        r1 = self.client.post(
            "/api/rides/sync-offline",
            data=json.dumps(batch),
            content_type="application/json",
            **p_hdr,
        )
        r2 = self.client.post(
            "/api/rides/sync-offline",
            data=json.dumps(batch),
            content_type="application/json",
            **p_hdr,
        )
        self.assertEqual(r1.json()["created_count"], 1)
        self.assertEqual(r2.json()["created_count"], 0)
        self.assertEqual(Ride.objects.filter(client_request_id="offline-uuid-001").count(), 1)

    def test_gps_direct_ride_without_landmarks_and_unapproved_driver_lock(self):
        _, p_hdr, _ = self._create_supabase_user(
            "gps_user@rural.sv", "+503 7777-8888", "Elena GPS", "passenger"
        )
        _, d_hdr, d_user = self._create_supabase_user(
            "pend_drv@rural.sv", "+503 7777-9999", "Mario Pendiente", "driver"
        )
        # Register driver but do NOT approve yet
        reg = self.client.post(
            "/api/driver/register",
            data=json.dumps({
                "full_name": "Mario Pendiente",
                "municipality_id": self.muni.id,
                "vehicle_type": "auto",
                "brand_model": "Nissan Sentra",
                "plate_number": "P-888-999",
            }),
            content_type="application/json",
            **d_hdr,
        )
        self.assertEqual(reg.status_code, 200)

        # Unapproved driver CANNOT toggle online -> 403
        online_attempt = self.client.post(
            "/api/driver/status",
            data=json.dumps({"is_online": True}),
            content_type="application/json",
            **d_hdr,
        )
        self.assertEqual(online_attempt.status_code, 403)
        me_drv = self.client.get("/api/auth/me", **d_hdr).json()
        self.assertFalse(me_drv["driver_profile"]["can_accept_rides"])
        self.assertFalse(me_drv["driver_profile"]["is_online"])

        # Passenger requests ride purely by GPS coordinates + addresses (NO landmarks!)
        gps_ride = self.client.post(
            "/api/rides/request",
            data=json.dumps({
                "vehicle_type": "auto",
                "origin_lat": 13.4812,
                "origin_lng": -88.1774,
                "origin_address": "Colonia Ciudad Pacífica, San Miguel",
                "origin_custom_note": "Casa portón azul",
                "dest_lat": 13.4833,
                "dest_lng": -88.1833,
                "dest_address": "Parque Guzmán, Centro de San Miguel",
                "payment_method": "cash",
            }),
            content_type="application/json",
            **p_hdr,
        )
        self.assertEqual(gps_ride.status_code, 200)
        gdata = gps_ride.json()
        self.assertEqual(gdata["origin"], "Colonia Ciudad Pacífica, San Miguel")
        self.assertEqual(gdata["destination"], "Parque Guzmán, Centro de San Miguel")

        # Approve driver + vehicle -> now can go online and receives the exact GPS address
        DriverProfile.objects.filter(user_id=d_user["user_id"]).update(approval_status="approved")
        Vehicle.objects.filter(driver_id=d_user["user_id"]).update(is_approved=True)
        self.assertEqual(
            self.client.post(
                "/api/driver/status",
                data=json.dumps({"is_online": True}),
                content_type="application/json",
                **d_hdr,
            ).status_code,
            200,
        )
        avail = self.client.get("/api/driver/available-rides", **d_hdr).json()
        self.assertEqual(len(avail["rides"]), 1)
        self.assertEqual(avail["rides"][0]["origin"], "Colonia Ciudad Pacífica, San Miguel")
        self.assertAlmostEqual(avail["rides"][0]["origin_lat"], 13.4812, places=4)
