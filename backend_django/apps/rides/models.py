from django.db import models
from apps.geography.models import Municipality, Landmark
from apps.users.models import AppUser, DriverProfile

class MunicipalRate(models.Model):
    VEHICLE_TYPES = [
        ("moto", "Moto"),
        ("auto", "Automóvil"),
        ("pickup", "Pick-up"),
    ]
    municipality = models.ForeignKey(Municipality, on_delete=models.CASCADE, related_name="rates")
    vehicle_type = models.CharField("Tipo de Vehículo", max_length=20, choices=VEHICLE_TYPES)
    base_fare = models.DecimalField("Tarifa Base ($)", max_digits=8, decimal_places=2)
    price_per_km = models.DecimalField("Precio por Km ($)", max_digits=8, decimal_places=2)
    rural_surcharge = models.DecimalField("Recargo Camino Rural ($)", max_digits=8, decimal_places=2, default=0.00)

    class Meta:
        verbose_name = "Tarifa Municipal"
        verbose_name_plural = "Tarifas por Municipio"
        unique_together = ("municipality", "vehicle_type")

    def __str__(self):
        return f"{self.municipality.name} - {self.get_vehicle_type_display()} (${self.base_fare})"


class Ride(models.Model):
    STATUS_CHOICES = [
        ("pending_sync", "Pendiente Sincronización Offline"),
        ("requested", "Buscando Conductor"),
        ("accepted", "Conductor en Camino"),
        ("in_progress", "Viaje en Curso"),
        ("completed", "Completado"),
        ("cancelled", "Cancelado"),
    ]
    CHANNEL_CHOICES = [
        ("app_online", "App Móvil (En Línea)"),
        ("app_offline_sync", "App Móvil (Reserva Offline)"),
        ("whatsapp", "Solicitud por WhatsApp"),
    ]
    PAYMENT_CHOICES = [
        ("cash", "Efectivo"),
        ("digital", "Pago Digital"),
    ]
    CANCELLED_BY_CHOICES = [
        ("passenger", "Pasajero"),
        ("driver", "Conductor"),
        ("system", "Sistema"),
    ]

    passenger = models.ForeignKey(AppUser, on_delete=models.PROTECT, related_name="passenger_rides")
    driver = models.ForeignKey(DriverProfile, on_delete=models.SET_NULL, null=True, blank=True, related_name="driver_rides")
    municipality = models.ForeignKey(Municipality, on_delete=models.PROTECT)
    vehicle_type = models.CharField("Vehículo Solicitado", max_length=20)

    origin_landmark = models.ForeignKey(
        Landmark,
        on_delete=models.PROTECT,
        related_name="origin_rides",
        null=True,
        blank=True,
    )
    origin_lat = models.FloatField("Latitud Origen", null=True, blank=True)
    origin_lng = models.FloatField("Longitud Origen", null=True, blank=True)
    origin_address = models.CharField("Dirección de Origen", max_length=255, blank=True)
    origin_custom_note = models.CharField("Seña de Origen", max_length=255, blank=True)

    dest_landmark = models.ForeignKey(
        Landmark,
        on_delete=models.PROTECT,
        related_name="dest_rides",
        null=True,
        blank=True,
    )
    dest_lat = models.FloatField("Latitud Destino", null=True, blank=True)
    dest_lng = models.FloatField("Longitud Destino", null=True, blank=True)
    dest_address = models.CharField("Dirección de Destino", max_length=255, blank=True)
    dest_custom_note = models.CharField("Destino / Seña", max_length=255, blank=True)

    client_request_id = models.CharField(
        "ID de Idempotencia Cliente",
        max_length=64,
        unique=True,
        null=True,
        blank=True,
        db_index=True,
    )
    source_channel = models.CharField("Canal de Origen", max_length=25, choices=CHANNEL_CHOICES, default="app_online")
    scheduled_for = models.DateTimeField("Reservado para", null=True, blank=True)
    estimated_fare = models.DecimalField("Tarifa Estimada ($)", max_digits=8, decimal_places=2)
    final_fare = models.DecimalField("Tarifa Final Cobrada ($)", max_digits=8, decimal_places=2, null=True, blank=True)
    commission_amount = models.DecimalField("Comisión Plataforma ($)", max_digits=8, decimal_places=2, default=0.00)
    payment_method = models.CharField("Método de Pago", max_length=20, choices=PAYMENT_CHOICES, default="cash")
    status = models.CharField("Estado", max_length=25, choices=STATUS_CHOICES, default="requested")
    passenger_rating = models.PositiveSmallIntegerField("Calificación al Conductor", null=True, blank=True)

    accepted_at = models.DateTimeField("Aceptado en", null=True, blank=True)
    started_at = models.DateTimeField("Iniciado en", null=True, blank=True)
    completed_at = models.DateTimeField("Completado en", null=True, blank=True)
    cancelled_at = models.DateTimeField("Cancelado en", null=True, blank=True)
    cancelled_by = models.CharField("Cancelado por", max_length=20, choices=CANCELLED_BY_CHOICES, blank=True)
    cancellation_reason = models.CharField("Motivo de Cancelación", max_length=255, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        verbose_name = "Viaje"
        verbose_name_plural = "Supervisión de Viajes"

    def __str__(self):
        return f"Viaje #{self.id} - {self.passenger.full_name} ({self.get_status_display()})"


class WalletTransaction(models.Model):
    TX_TYPES = [
        ("ride_cash_commission", "Comisión Viaje Efectivo (-)"),
        ("ride_digital_earning", "Ganancia Neta Viaje Digital (+)"),
        ("driver_topup", "Recarga de Saldo (+)"),
        ("payout", "Liquidación / Retiro (-)"),
        ("adjustment", "Ajuste Administrativo"),
    ]

    driver = models.ForeignKey(
        DriverProfile,
        on_delete=models.PROTECT,
        related_name="wallet_transactions",
        verbose_name="Conductor",
    )
    ride = models.ForeignKey(
        Ride,
        on_delete=models.SET_NULL,
        null=True,
        blank=True,
        related_name="wallet_transactions",
        verbose_name="Viaje Asociado",
    )
    tx_type = models.CharField("Tipo de Movimiento", max_length=30, choices=TX_TYPES)
    amount = models.DecimalField("Monto ($)", max_digits=10, decimal_places=2)
    balance_after = models.DecimalField("Saldo Resultante ($)", max_digits=10, decimal_places=2)
    notes = models.CharField("Detalle / Referencia", max_length=255, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        verbose_name = "Movimiento de Billetera"
        verbose_name_plural = "Libro Mayor de Billeteras"
        ordering = ["-created_at"]

    def __str__(self):
        return f"{self.driver.user.full_name} | {self.get_tx_type_display()} | ${self.amount}"

