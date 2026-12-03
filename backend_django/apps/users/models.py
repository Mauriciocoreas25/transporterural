from django.db import models
from apps.geography.models import Municipality

class AppUser(models.Model):
    ROLE_CHOICES = [
        ("passenger", "Pasajero"),
        ("driver", "Conductor"),
        ("admin", "Administrador"),
    ]
    supabase_uid = models.UUIDField(
        "Supabase Auth UID", unique=True, null=True, blank=True, db_index=True
    )
    email = models.EmailField("Correo Electrónico", blank=True, db_index=True)
    phone = models.CharField("Teléfono (+503)", max_length=20, unique=True)
    full_name = models.CharField("Nombre Completo", max_length=120)
    role = models.CharField("Rol", max_length=20, choices=ROLE_CHOICES, default="passenger")
    rating = models.DecimalField("Calificación", max_digits=3, decimal_places=2, default=5.00)
    is_verified = models.BooleanField("Teléfono Verificado", default=False)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        verbose_name = "Usuario"
        verbose_name_plural = "Usuarios (Pasajeros y Conductores)"

    def __str__(self):
        return f"{self.full_name} ({self.phone})"


class DriverProfile(models.Model):
    STATUS_CHOICES = [
        ("pending", "Pendiente de Revisión"),
        ("approved", "Aprobado"),
        ("suspended", "Suspendido"),
    ]
    user = models.OneToOneField(AppUser, on_delete=models.CASCADE, primary_key=True, related_name="driver_profile")
    municipality = models.ForeignKey(Municipality, on_delete=models.PROTECT, verbose_name="Municipio Base")
    approval_status = models.CharField("Estado de Aprobación", max_length=20, choices=STATUS_CHOICES, default="pending")
    is_online = models.BooleanField("Disponible en Línea", default=False)
    current_lat = models.FloatField(null=True, blank=True)
    current_lng = models.FloatField(null=True, blank=True)
    wallet_balance = models.DecimalField("Saldo / Billetera ($)", max_digits=10, decimal_places=2, default=0.00)
    credit_limit = models.DecimalField(
        "Límite de Crédito Comisiones ($)",
        max_digits=10,
        decimal_places=2,
        default=10.00,
        help_text="Saldo negativo máximo permitido por comisiones en efectivo antes de pausar asignaciones.",
    )

    class Meta:
        verbose_name = "Conductor"
        verbose_name_plural = "Conductores"

    def __str__(self):
        return f"Conductor: {self.user.full_name} [{self.get_approval_status_display()}]"


class Vehicle(models.Model):
    VEHICLE_TYPES = [
        ("moto", "Moto"),
        ("auto", "Automóvil"),
        ("pickup", "Pick-up (Carga / Rural)"),
    ]
    driver = models.ForeignKey(DriverProfile, on_delete=models.CASCADE, related_name="vehicles")
    vehicle_type = models.CharField("Tipo de Vehículo", max_length=20, choices=VEHICLE_TYPES)
    brand_model = models.CharField("Marca y Modelo", max_length=100)
    plate_number = models.CharField("Número de Placa", max_length=20, unique=True)
    license_doc_url = models.CharField("Ruta/URL Licencia (Supabase Storage)", max_length=500, blank=True)
    circulation_card_url = models.CharField("Ruta/URL Tarjeta Circulación (Supabase Storage)", max_length=500, blank=True)
    is_approved = models.BooleanField("Vehículo y Documentos Aprobados", default=False)

    class Meta:
        verbose_name = "Vehículo y Documentos"
        verbose_name_plural = "Vehículos y Documentos"

    def __str__(self):
        return f"{self.get_vehicle_type_display()} - {self.brand_model} ({self.plate_number})"


class PhoneOTP(models.Model):
    phone = models.CharField("Teléfono (+503)", max_length=20, db_index=True)
    ip_address = models.GenericIPAddressField("IP Solicitante", null=True, blank=True, db_index=True)
    code_hash = models.CharField("Hash OTP", max_length=128)
    attempts = models.PositiveSmallIntegerField("Intentos fallidos", default=0)
    is_used = models.BooleanField("Usado", default=False)
    expires_at = models.DateTimeField("Expira en")
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        verbose_name = "Código OTP"
        verbose_name_plural = "Códigos OTP (Auditoría)"
        ordering = ["-created_at"]

    def __str__(self):
        return f"OTP {self.phone} ({'usado' if self.is_used else 'activo'})"


class RefreshToken(models.Model):
    user = models.ForeignKey(
        AppUser,
        on_delete=models.CASCADE,
        related_name="refresh_tokens",
        verbose_name="Usuario",
    )
    jti = models.CharField("Token ID (jti)", max_length=64, unique=True, db_index=True)
    is_revoked = models.BooleanField("Revocado", default=False)
    expires_at = models.DateTimeField("Expira en")
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        verbose_name = "Sesión Refresh Token"
        verbose_name_plural = "Sesiones Activas (Refresh Tokens)"
        ordering = ["-created_at"]

    def __str__(self):
        return f"Token {self.jti[:8]}... ({self.user.phone}) [{'revocado' if self.is_revoked else 'activo'}]"

