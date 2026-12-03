from django.contrib import admin
from unfold.admin import ModelAdmin
from .models import Department, Municipality, Canton, Community, Landmark

@admin.register(Department)
class DepartmentAdmin(ModelAdmin):
    list_display = ("name", "is_active")

@admin.register(Municipality)
class MunicipalityAdmin(ModelAdmin):
    list_display = ("name", "department", "commission_percentage", "is_active")
    list_filter = ("department", "is_active")
    list_editable = ("commission_percentage", "is_active")

@admin.register(Canton)
class CantonAdmin(ModelAdmin):
    list_display = ("name", "municipality", "is_active")
    list_filter = ("municipality",)

@admin.register(Community)
class CommunityAdmin(ModelAdmin):
    list_display = ("name", "canton", "is_active")
    search_fields = ("name",)

@admin.register(Landmark)
class LandmarkAdmin(ModelAdmin):
    list_display = ("name", "category", "community", "lat", "lng")
    list_filter = ("category", "community__canton__municipality")
    search_fields = ("name", "community__name")

