#!/usr/bin/env bash
set -euo pipefail

echo "============================================================"
echo " Preparación de VPS Azure (Standard_B2ats_v2 - 1 GiB RAM)"
echo " Red de Transporte Rural - Limpieza + Swap + Docker + UFW"
echo "============================================================"

if [[ $EUID -ne 0 ]]; then
  echo "Ejecuta este script con sudo: sudo bash deploy/setup_azure_vps.sh"
  exit 1
fi

read -r -p "¿Confirmas eliminar WordPress/Apache/Nginx/MySQL existentes en esta VPS? (escribe SI para continuar): " CONFIRM
if [[ "$CONFIRM" != "SI" ]]; then
  echo "Cancelado por el usuario."
  exit 0
fi

echo "[1/6] Deteniendo y limpiando servicios antiguos (Apache, Nginx, MySQL/MariaDB, PHP)..."
systemctl stop apache2 nginx mysql mariadb php*-fpm 2>/dev/null || true
systemctl disable apache2 nginx mysql mariadb 2>/dev/null || true
apt-get purge -y 'apache2*' 'nginx*' 'mysql-server*' 'mariadb-server*' 'php*' 2>/dev/null || true
rm -rf /var/www/html/wp-* /var/www/wordpress 2>/dev/null || true
apt-get autoremove -y
apt-get autoclean -y

echo "[2/6] Actualizando sistema e instalando utilidades de seguridad (UFW + Fail2ban)..."
apt-get update -y
apt-get upgrade -y
apt-get install -y ca-certificates curl gnupg ufw fail2ban git

echo "[3/6] Configurando archivo SWAP de 2 GB (clave para 1 GiB RAM en Standard_B2ats_v2)..."
if [[ ! -f /swapfile ]]; then
  fallocate -l 2G /swapfile
  chmod 600 /swapfile
  mkswap /swapfile
  swapon /swapfile
  echo '/swapfile none swap sw 0 0' >> /etc/fstab
  sysctl vm.swappiness=20
  echo 'vm.swappiness=20' > /etc/sysctl.d/99-swap.conf
fi

echo "[4/6] Instalando Docker Engine y Docker Compose plugin..."
if ! command -v docker >/dev/null 2>&1; then
  curl -fsSL https://get.docker.com | sh
fi
systemctl enable docker
systemctl start docker

if [[ -n "${SUDO_USER:-}" ]]; then
  usermod -aG docker "$SUDO_USER" || true
fi

echo "[5/6] Configurando Firewall UFW (solo puertos 22, 80 y 443)..."
ufw default deny incoming
ufw default allow outgoing
ufw allow 22/tcp
ufw allow 80/tcp
ufw allow 443/tcp
ufw --force enable

echo "[6/6] Activando Fail2ban para proteger SSH..."
systemctl enable fail2ban
systemctl restart fail2ban

echo "============================================================"
echo " ¡VPS lista!"
echo " Cierra y vuelve a abrir tu sesión SSH para usar Docker sin sudo."
echo " Luego configura .env y ejecuta:"
echo "   docker compose -f docker-compose.prod.yml up -d --build"
echo "============================================================"
