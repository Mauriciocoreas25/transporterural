from django.contrib import admin
from unfold.admin import ModelAdmin, TabularInline
from .models import AppUser, DriverProfile, PhoneOTP, RefreshToken, Vehicle

class VehicleInline(TabularInline):
    model = Vehicle
    extra = 0

@admin.register(AppUser)
class AppUserAdmin(ModelAdmin):
    list_display = ("full_name", "email", "phone", "role", "rating", "is_verified", "created_at")
    list_filter = ("role", "is_verified")
    search_fields = ("full_name", "email", "phone", "supabase_uid")

@admin.register(DriverProfile)
class DriverProfileAdmin(ModelAdmin):
    list_display = ("user", "municipality", "approval_status", "is_online", "wallet_balance", "credit_limit")
    list_filter = ("approval_status", "municipality", "is_online")
    list_editable = ("approval_status", "credit_limit")
    inlines = [VehicleInline]
    actions = ["approve_drivers", "approve_drivers_and_vehicles"]

    @admin.action(description="Aprobar solo perfiles de conductores seleccionados")
    def approve_drivers(self, request, queryset):
        queryset.update(approval_status="approved")

    @admin.action(description="Aprobar conductores y sus vehículos")
    def approve_drivers_and_vehicles(self, request, queryset):
        queryset.update(approval_status="approved")
        Vehicle.objects.filter(driver__in=queryset).update(is_approved=True)

@admin.register(Vehicle)
class VehicleAdmin(ModelAdmin):
    list_display = ("plate_number", "vehicle_type", "brand_model", "driver", "is_approved")
    list_filter = ("vehicle_type", "is_approved")
    list_editable = ("is_approved",)


@admin.register(PhoneOTP)
class PhoneOTPAdmin(ModelAdmin):
    list_display = ("phone", "ip_address", "attempts", "is_used", "expires_at", "created_at")
    list_filter = ("is_used",)
    search_fields = ("phone", "ip_address")
    readonly_fields = ("phone", "ip_address", "code_hash", "attempts", "is_used", "expires_at", "created_at")


@admin.register(RefreshToken)
class RefreshTokenAdmin(ModelAdmin):
    list_display = ("user", "jti", "is_revoked", "expires_at", "created_at")
    list_filter = ("is_revoked",)
    search_fields = ("user__phone", "user__full_name", "jti")
    readonly_fields = ("user", "jti", "expires_at", "created_at")
    actions = ["revoke_selected_sessions"]

    @admin.action(description="Revocar sesiones seleccionadas")
    def revoke_selected_sessions(self, request, queryset):
        queryset.update(is_revoked=True)

