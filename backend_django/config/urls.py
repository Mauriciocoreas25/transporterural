from django.conf import settings
from django.contrib import admin
from django.urls import path
from apps.api import api

urlpatterns = [
    path(getattr(settings, "ADMIN_URL_PATH", "admin/"), admin.site.urls),
    path("api/", api.urls),
]
