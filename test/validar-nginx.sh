#!/usr/bin/env bash
# Rellena las plantillas de nginx con valores de ejemplo y las revisa con
# nginx -t dentro de un contenedor nginx:stable. Necesita Docker y openssl.
# Se corre en CI; en tu máquina: test/validar-nginx.sh
set -euo pipefail

RAIZ_REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/plantillas.sh
source "$RAIZ_REPO/lib/plantillas.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/conf.d"

# certificado <dominio>: uno autofirmado donde lo dejaría certbot.
certificado() {
  local dir="$TMP/letsencrypt/live/$1"
  mkdir -p "$dir"
  openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=$1" \
    -keyout "$dir/privkey.pem" -out "$dir/fullchain.pem" 2>/dev/null
}

cp "$RAIZ_REPO/plantillas/nginx-comun.conf" "$TMP/conf.d/00-autoalojado.conf"
cp "$RAIZ_REPO/plantillas/nginx-defecto.conf" "$TMP/conf.d/01-defecto.conf"

# Dos apps con HTTPS, para ver que pueden convivir, y una esperando su certificado.
certificado app.ejemplo.com
certificado otra.ejemplo.com
rellenar_plantilla "$RAIZ_REPO/plantillas/nginx-app.conf" NOMBRE=teleconsulta \
  DOMINIO=app.ejemplo.com PUERTO=3001 TAMANO_SUBIDA=10m CACHE_ESTATICOS=7d \
  > "$TMP/conf.d/teleconsulta.conf"
rellenar_plantilla "$RAIZ_REPO/plantillas/nginx-app.conf" NOMBRE=otra-app \
  DOMINIO=otra.ejemplo.com PUERTO=3002 TAMANO_SUBIDA=50m CACHE_ESTATICOS=off \
  > "$TMP/conf.d/otra-app.conf"
rellenar_plantilla "$RAIZ_REPO/plantillas/nginx-acme.conf" DOMINIO=nueva.ejemplo.com \
  > "$TMP/conf.d/nueva.conf"
chmod -R a+rX "$TMP"

docker run --rm \
  -v "$TMP/conf.d:/etc/nginx/conf.d:ro" \
  -v "$TMP/letsencrypt:/etc/letsencrypt:ro" \
  nginx:stable nginx -t
