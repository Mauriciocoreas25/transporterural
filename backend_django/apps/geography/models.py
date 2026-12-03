from django.db import models

class Department(models.Model):
    name = models.CharField("Departamento", max_length=100, unique=True)
    is_active = models.BooleanField("Activo", default=True)

    class Meta:
        verbose_name = "Departamento"
        verbose_name_plural = "Departamentos"

    def __str__(self):
        return self.name


class Municipality(models.Model):
    department = models.ForeignKey(Department, on_delete=models.PROTECT, related_name="municipalities")
    name = models.CharField("Municipio", max_length=100)
    commission_percentage = models.DecimalField("Comisión Plataforma (%)", max_digits=5, decimal_places=2, default=15.00)
    is_active = models.BooleanField("Operación Activa", default=False, help_text="Activa este municipio cuando tengas conductores aprobados.")
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        verbose_name = "Municipio"
        verbose_name_plural = "Municipios"
        unique_together = ("department", "name")

    def __str__(self):
        return f"{self.name} ({self.department.name})"


class Canton(models.Model):
    municipality = models.ForeignKey(Municipality, on_delete=models.CASCADE, related_name="cantons")
    name = models.CharField("Cantón", max_length=120)
    is_active = models.BooleanField("Activo", default=True)

    class Meta:
        verbose_name = "Cantón"
        verbose_name_plural = "Cantones"

    def __str__(self):
        return f"{self.name} - {self.municipality.name}"


class Community(models.Model):
    canton = models.ForeignKey(Canton, on_delete=models.CASCADE, related_name="communities")
    name = models.CharField("Comunidad / Caserío", max_length=120)
    center_lat = models.FloatField("Latitud Referencia", null=True, blank=True)
    center_lng = models.FloatField("Longitud Referencia", null=True, blank=True)
    is_active = models.BooleanField("Activo", default=True)

    class Meta:
        verbose_name = "Comunidad / Caserío"
        verbose_name_plural = "Comunidades y Caseríos"

    def __str__(self):
        return f"{self.name} ({self.canton.name})"


class Landmark(models.Model):
    CATEGORY_CHOICES = [
        ("iglesia", "Iglesia"),
        ("escuela", "Escuela / Centro Escolar"),
        ("tienda", "Tienda / Comercio"),
        ("cancha", "Cancha / Parque"),
        ("desvio", "Desvío / Calle Principal"),
        ("otro", "Otro Punto de Referencia"),
    ]
    community = models.ForeignKey(Community, on_delete=models.CASCADE, related_name="landmarks")
    name = models.CharField("Nombre del Punto de Referencia", max_length=150)
    category = models.CharField("Categoría", max_length=30, choices=CATEGORY_CHOICES, default="iglesia")
    lat = models.FloatField("Latitud GPS")
    lng = models.FloatField("Longitud GPS")

    class Meta:
        verbose_name = "Punto de Referencia"
        verbose_name_plural = "Puntos de Referencia"

    def __str__(self):
        return f"{self.name} ({self.community.name})"

