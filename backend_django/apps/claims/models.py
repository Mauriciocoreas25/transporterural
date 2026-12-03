from django.db import models
from apps.rides.models import Ride
from apps.users.models import AppUser

class Claim(models.Model):
    STATUS_CHOICES = [
        ("open", "Abierto"),
        ("investigating", "En Investigación"),
        ("resolved", "Resuelto"),
    ]
    ride = models.ForeignKey(Ride, on_delete=models.CASCADE, related_name="claims")
    reported_by = models.ForeignKey(AppUser, on_delete=models.CASCADE)
    description = models.TextField("Descripción del Reclamo")
    status = models.CharField("Estado", max_length=20, choices=STATUS_CHOICES, default="open")
    admin_resolution = models.TextField("Resolución del Administrador", blank=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        verbose_name = "Reclamo"
        verbose_name_plural = "Gestión de Reclamos"

    def __str__(self):
        return f"Reclamo #{self.id} - Viaje #{self.ride_id} ({self.get_status_display()})"

