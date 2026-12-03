from django.contrib import admin
from unfold.admin import ModelAdmin
from .models import Claim

@admin.register(Claim)
class ClaimAdmin(ModelAdmin):
    list_display = ("id", "ride", "reported_by", "status", "created_at")
    list_filter = ("status",)
    list_editable = ("status",)

