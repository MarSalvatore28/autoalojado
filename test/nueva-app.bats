#!/usr/bin/env bats
# nueva-app.sh sobre un servidor de mentira.

setup() {
  load ayudante
  preparar_raiz_falsa
  APPS="$AUTOALOJADO_RAIZ/srv/apps"
  NGINX="$AUTOALOJADO_RAIZ/etc/nginx"
}

# Simula que certbot ya entregó el certificado del dominio.
con_certificado() {
  mkdir -p "$AUTOALOJADO_RAIZ/etc/letsencrypt/live/$1"
  : > "$AUTOALOJADO_RAIZ/etc/letsencrypt/live/$1/fullchain.pem"
}

@test "crea carpetas, .env, app.conf, ecosystem y el sitio de nginx" {
  run "$RAIZ_REPO/nueva-app.sh" --compartir uploads teleconsulta app.ejemplo.com 3001
  echo "$output"
  [ "$status" -eq 0 ]
  [ -d "$APPS/teleconsulta/releases" ]
  [ -d "$APPS/teleconsulta/shared/uploads" ]
  [ -d "$APPS/teleconsulta/logs" ]
  [ -f "$APPS/teleconsulta/shared/.env" ]
  grep -qx 'PUERTO=3001' "$APPS/teleconsulta/app.conf"
  grep -qx 'COMPARTIDOS="uploads"' "$APPS/teleconsulta/app.conf"
  grep -q "PORT: '3001'" "$APPS/teleconsulta/ecosystem.config.cjs"
  grep -q "cwd: '/srv/apps/teleconsulta/current'" "$APPS/teleconsulta/ecosystem.config.cjs"
  grep -q 'server 127.0.0.1:3001;' "$NGINX/sites-available/teleconsulta.conf"
  [ -f "$NGINX/conf.d/autoalojado.conf" ]
  run ! grep -rq '{{' "$APPS/teleconsulta" "$NGINX"
}

@test "sin certificado, pide uno a certbot por webroot" {
  run "$RAIZ_REPO/nueva-app.sh" --correo yo@ejemplo.com teleconsulta app.ejemplo.com 3001
  [ "$status" -eq 0 ]
  grep -q '^certbot certonly --webroot -w /var/www/certbot -d app.ejemplo.com .*--email yo@ejemplo.com' "$LLAMADAS"
}

@test "con certificado no llama a certbot" {
  con_certificado app.ejemplo.com
  run "$RAIZ_REPO/nueva-app.sh" teleconsulta app.ejemplo.com 3001
  [ "$status" -eq 0 ]
  run ! grep -q '^certbot' "$LLAMADAS"
  grep -q '^nginx -t' "$LLAMADAS"
  grep -q '^systemctl reload nginx' "$LLAMADAS"
}

@test "correrlo dos veces deja todo igual y no pisa el .env" {
  con_certificado app.ejemplo.com
  run "$RAIZ_REPO/nueva-app.sh" teleconsulta app.ejemplo.com 3001
  [ "$status" -eq 0 ]
  echo "SECRETO=mio" >> "$APPS/teleconsulta/shared/.env"
  antes=$(huella)
  run "$RAIZ_REPO/nueva-app.sh" teleconsulta app.ejemplo.com 3001
  [ "$status" -eq 0 ]
  [ "$(huella)" = "$antes" ]
  grep -qx 'SECRETO=mio' "$APPS/teleconsulta/shared/.env"
  [[ $output == *"sin cambios"* ]]
}

@test "al correrlo de nuevo conserva las opciones que no se repiten" {
  con_certificado app.ejemplo.com
  run "$RAIZ_REPO/nueva-app.sh" --salud /api/salud --instancias 2 teleconsulta app.ejemplo.com 3001
  [ "$status" -eq 0 ]
  run "$RAIZ_REPO/nueva-app.sh" teleconsulta app.ejemplo.com 3002
  [ "$status" -eq 0 ]
  grep -qx 'RUTA_SALUD=/api/salud' "$APPS/teleconsulta/app.conf"
  grep -qx 'INSTANCIAS=2' "$APPS/teleconsulta/app.conf"
  grep -qx 'PUERTO=3002' "$APPS/teleconsulta/app.conf"
}

@test "no deja usar un puerto que ya es de otra app" {
  con_certificado uno.ejemplo.com
  run "$RAIZ_REPO/nueva-app.sh" uno uno.ejemplo.com 3001
  [ "$status" -eq 0 ]
  run "$RAIZ_REPO/nueva-app.sh" dos dos.ejemplo.com 3001
  [ "$status" -eq 2 ]
  [[ $output == *"ya es de la app uno"* ]]
  [ ! -d "$APPS/dos" ]
}

@test "no deja usar un puerto donde ya escucha otro programa" {
  crear_stub ss 'echo "LISTEN 0 511 127.0.0.1:5432 0.0.0.0:*"'
  run "$RAIZ_REPO/nueva-app.sh" teleconsulta app.ejemplo.com 5432
  [ "$status" -eq 2 ]
  [[ $output == *"ya hay un programa escuchando"* ]]
}

@test "no deja repetir un dominio" {
  con_certificado app.ejemplo.com
  run "$RAIZ_REPO/nueva-app.sh" uno app.ejemplo.com 3001
  [ "$status" -eq 0 ]
  run "$RAIZ_REPO/nueva-app.sh" dos app.ejemplo.com 3002
  [ "$status" -eq 2 ]
}

@test "datos no válidos terminan con código 2 sin tocar nada" {
  antes=$(huella)
  run "$RAIZ_REPO/nueva-app.sh" Tele app.ejemplo.com 3001
  [ "$status" -eq 2 ]
  run "$RAIZ_REPO/nueva-app.sh" tele http://app.ejemplo.com 3001
  [ "$status" -eq 2 ]
  run "$RAIZ_REPO/nueva-app.sh" tele app.ejemplo.com 80
  [ "$status" -eq 2 ]
  run "$RAIZ_REPO/nueva-app.sh" tele app.ejemplo.com
  [ "$status" -eq 2 ]
  run "$RAIZ_REPO/nueva-app.sh" --script ../fuera.js tele app.ejemplo.com 3001
  [ "$status" -eq 2 ]
  run "$RAIZ_REPO/nueva-app.sh" --desconocida tele app.ejemplo.com 3001
  [ "$status" -eq 2 ]
  [ "$(huella)" = "$antes" ]
}

@test "si certbot falla, termina con error y explica qué revisar" {
  crear_stub certbot 'exit 1'
  run "$RAIZ_REPO/nueva-app.sh" teleconsulta app.ejemplo.com 3001
  [ "$status" -eq 1 ]
  [[ $output == *"registro A"* ]]
}
