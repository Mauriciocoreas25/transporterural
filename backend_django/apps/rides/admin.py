from django.contrib import admin
from django.db import transaction
from django.db.models import F
from unfold.admin import ModelAdmin
from .models import MunicipalRate, Ride, WalletTransaction


@admin.register(MunicipalRate)
class MunicipalRateAdmin(ModelAdmin):
    list_display = ("municipality", "vehicle_type", "base_fare", "price_per_km", "rural_surcharge")
    list_filter = ("municipality", "vehicle_type")
    list_editable = ("base_fare", "price_per_km", "rural_surcharge")


@admin.register(Ride)
class RideAdmin(ModelAdmin):
    list_display = (
        "id",
        "municipality",
        "passenger",
        "driver",
        "vehicle_type",
        "payment_method",
        "source_channel",
        "estimated_fare",
        "final_fare",
        "commission_amount",
        "status",
        "cancelled_by",
        "created_at",
    )
    list_filter = ("status", "payment_method", "source_channel", "municipality", "vehicle_type")
    search_fields = (
        "passenger__full_name",
        "passenger__phone",
        "origin_address",
        "dest_address",
        "origin_landmark__name",
        "client_request_id",
    )


@admin.register(WalletTransaction)
class WalletTransactionAdmin(ModelAdmin):
    list_display = ("id", "driver", "tx_type", "amount", "balance_after", "ride", "notes", "created_at")
    list_filter = ("tx_type", "driver__municipality")
    search_fields = ("driver__user__full_name", "driver__user__phone", "notes")
    readonly_fields = ("balance_after", "created_at")

    def save_model(self, request, obj, form, change):
        # Si un administrador registra una recarga, liquidación o ajuste manual,
        # se actualiza atómicamente el saldo de la billetera del conductor.
        if not change:
            with transaction.atomic():
                driver = obj.driver
                driver.__class__.objects.filter(pk=driver.pk).update(
                    wallet_balance=F("wallet_balance") + obj.amount
                )
                driver.refresh_from_db(fields=["wallet_balance"])
                obj.balance_after = driver.wallet_balance
                super().save_model(request, obj, form, change)
        else:
            super().save_model(request, obj, form, change)
