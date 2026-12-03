# Guía de Despliegue en Azure VPS (`Standard_B2ats_v2`)

Esta guía deja corriendo **Django + Gunicorn + WhiteNoise + Caddy (HTTPS automático Let's Encrypt)** en tu VM de Azure de forma segura y optimizada para **2 vCPU / 1 GiB RAM**.

---

## Paso 1 — Puertos en Azure Portal (Network Security Group)
En **Azure Portal -> tu Máquina Virtual -> Redes (Networking)**:
1. Permite solo estos 3 puertos de entrada (**Inbound port rules**):
   - `22` (SSH)
   - `80` (HTTP — necesario para emitir/renovar el certificado SSL automático)
   - `443` (HTTPS)
2. **No abras el puerto `8000`** hacia internet (el backend corre aislado dentro de Docker y solo Caddy habla con él).
3. Copia tu **Dirección IP pública** de Azure (ejemplo: `20.120.45.10`).
   - Si todavía no tienes dominio propio, tu dominio HTTPS gratuito será: **`20.120.45.10.sslip.io`** (reemplaza por tu IP real).

---

## Paso 2 — Subir el código a la VPS y limpiar WordPress
> ⚠️ Antes de limpiar, asegúrate de no necesitar ningún respaldo de tu tienda WordPress.
> *(Alternativa aún más limpia: en Azure Portal puedes crear una VM nueva con **Ubuntu 24.04 LTS** y eliminar la anterior).*

Conéctate por SSH desde PowerShell en tu PC:
```powershell
ssh tu_usuario@TU_IP_AZURE
```

Sube el proyecto a GitHub (repositorio privado, **verificando que `.env` NO se suba**) y clónalo en la VPS, o cópialo con `scp`. Luego ejecuta el script de limpieza y endurecimiento:
```bash
cd ~/red_transporte_rural
sudo bash deploy/setup_azure_vps.sh
```
Cierra y vuelve a abrir tu sesión SSH (`exit` y vuelve a entrar) para usar `docker` sin `sudo`.

---

## Paso 3 — Configurar `.env` de Producción en la VPS
Dentro de `~/red_transporte_rural`, crea tu `.env` de producción:
```bash
cp .env.example .env
python3 -c "import secrets; print('SECRET_KEY=' + secrets.token_urlsafe(50))"
nano .env
```

Asegúrate de llenar estos valores en `.env`:
```env
DOMAIN=TU_IP_AZURE.sslip.io
SECRET_KEY=<clave_generada_de_mas_de_50_caracteres>
DEBUG=False
ALLOWED_HOSTS=TU_IP_AZURE.sslip.io,localhost,127.0.0.1
CSRF_TRUSTED_ORIGINS=https://TU_IP_AZURE.sslip.io
CORS_ALLOWED_ORIGINS=https://TU_IP_AZURE.sslip.io
ADMIN_URL_PATH=panel-rural-admin/

DATABASE_URL=postgresql://USER:NUEVA_PASSWORD_ROTADA@HOST:6543/postgres
SUPABASE_URL=https://ysbzanjtxupihkwtqigc.supabase.co
SUPABASE_PUBLISHABLE_KEY=sb_publishable_j1L7qfjdZEZCsa8LCnjceA_YN6ORFCU
```

> 🔐 **Importante:** Rota primero la contraseña de tu base de datos en **Supabase Dashboard -> Project Settings -> Database** antes de pegarla en el `.env` de producción.

---

## Paso 4 — Levantar la Plataforma con HTTPS Automático
```bash
cd ~/red_transporte_rural
docker compose -f docker-compose.prod.yml up -d --build
```

Verifica que todo levantó bien (y revisa logs de Caddy para confirmar emisión del certificado Let's Encrypt):
```bash
docker compose -f docker-compose.prod.yml ps
docker compose -f docker-compose.prod.yml logs -f caddy
```

Prueba desde tu navegador o PowerShell:
- Healthcheck API: `https://TU_IP_AZURE.sslip.io/api/health` -> debe responder `{"status":"ok","version":"2.0.0","auth":"supabase"}`
- Panel Admin Unfold: `https://TU_IP_AZURE.sslip.io/panel-rural-admin/`

Si aún no creaste tu superusuario de Django Admin en Supabase:
```bash
docker exec -it rural_transport_api python manage.py createsuperuser
```

---

## Paso 5 — Compilar las Apps Flutter apuntando a tu Servidor Real (HTTPS)
Desde tu PC Windows, compila los APKs de producción pasando la URL HTTPS de Azure vía `--dart-define`:

```powershell
# App Pasajeros
cd c:\Users\jcore\Desktop\red_transporte_rural\passenger_app
flutter build apk --release `
  --dart-define=API_BASE_URL=https://TU_IP_AZURE.sslip.io/api `
  --dart-define=SUPABASE_URL=https://ysbzanjtxupihkwtqigc.supabase.co `
  --dart-define=SUPABASE_PUBLISHABLE_KEY=sb_publishable_j1L7qfjdZEZCsa8LCnjceA_YN6ORFCU

# App Conductores
cd c:\Users\jcore\Desktop\red_transporte_rural\driver_app
flutter build apk --release `
  --dart-define=API_BASE_URL=https://TU_IP_AZURE.sslip.io/api `
  --dart-define=SUPABASE_URL=https://ysbzanjtxupihkwtqigc.supabase.co `
  --dart-define=SUPABASE_PUBLISHABLE_KEY=sb_publishable_j1L7qfjdZEZCsa8LCnjceA_YN6ORFCU
```
