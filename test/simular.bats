#!/usr/bin/env bats
# --simular no escribe nada ni llama a comandos que cambien el sistema.

setup() {
  load ayudante
  preparar_raiz_falsa
}

# Llamadas que solo leen y que se permiten durante una simulación.
SOLO_LECTURA='^(ss |dpkg --print-architecture|docker compose version|docker inspect |docker exec -i [^ ]+ psql .*-tAc SELECT |docker exec -i [^ ]+ pg_restore --list|systemd-analyze calendar |pm2 jlist|systemctl (is-active|show) |curl -fsS -o /dev/null )'

# sin_cambios <comando ...>: corre el comando y revisa que no haya cambiado nada.
sin_cambios() {
  local antes despues
  antes=$(huella)
  run "$@"
  despues=$(huella)
  echo "$output"
  if [[ $antes != "$despues" ]]; then
    echo "cambió la raíz falsa:"
    diff <(echo "$antes") <(echo "$despues") || true
    return 1
  fi
  if grep -vE "$SOLO_LECTURA" "$LLAMADAS" | grep -q .; then
    echo "llamadas que no son de solo lectura:"
    grep -vE "$SOLO_LECTURA" "$LLAMADAS"
    return 1
  fi
}

@test "preparar-servidor.sh --simular no cambia nada" {
  sin_cambios "$RAIZ_REPO/preparar-servidor.sh" --simular \
    --llave "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEjemplo yo@laptop" --correo yo@ejemplo.com
  [ "$status" -eq 0 ]
  [[ $output == *"[simular] apt-get install"* ]]
  [[ $output == *"[simular] ufw allow 443/tcp"* ]]
  [[ $output == *"Fue una simulación"* ]]
}

@test "preparar-servidor.sh --simular sobre un servidor ya preparado tampoco cambia nada" {
  # Primero se prepara la raíz falsa de verdad (con los comandos falsos).
  run "$RAIZ_REPO/preparar-servidor.sh" --si \
    --llave "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEjemplo yo@laptop"
  [ "$status" -eq 0 ]
  : > "$LLAMADAS"
  sin_cambios "$RAIZ_REPO/preparar-servidor.sh" --simular
  [ "$status" -eq 0 ]
}

@test "nueva-app.sh --simular no cambia nada" {
  sin_cambios "$RAIZ_REPO/nueva-app.sh" --simular teleconsulta app.ejemplo.com 3001
  [ "$status" -eq 0 ]
  [[ $output == *"[simular] crear la carpeta"* ]]
  [[ $output == *"[simular] certbot certonly"* ]]
}

@test "desplegar.sh --simular no cambia nada" {
  crear_app_falsa demo
  sin_cambios "$RAIZ_REPO/desplegar.sh" --simular demo https://github.com/MarSalvatore28/teleconsulta.git main
  [ "$status" -eq 0 ]
  [[ $output == *"[simular] git clone"* ]]
  [[ $output == *"[simular] en releases/"*"npm ci --omit=dev"* ]]
  [[ $output == *"[simular] pm2 startOrReload"* ]]
}

@test "desplegar.sh --simular muestra qué releases borraría" {
  crear_app_falsa demo
  for r in 20261101090000 20261102090000 20261103090000 20261104090000 20261105090000; do
    mkdir -p "$AUTOALOJADO_RAIZ/srv/apps/demo/releases/$r"
  done
  sin_cambios "$RAIZ_REPO/desplegar.sh" --simular demo /srv/git/demo.git
  [ "$status" -eq 0 ]
  [[ $output == *"[simular] rm -rf "*"20261101090000"* ]]
  [[ $output != *"rm -rf "*"20261102090000"* ]]
}

@test "revertir.sh --simular no cambia nada" {
  requerir_enlaces
  crear_app_falsa demo
  mkdir -p "$AUTOALOJADO_RAIZ/srv/apps/demo/releases/"{20261101090000,20261102090000}
  ln -s releases/20261102090000 "$AUTOALOJADO_RAIZ/srv/apps/demo/current"
  sin_cambios "$RAIZ_REPO/revertir.sh" --simular demo
  [ "$status" -eq 0 ]
  [[ $output == *"apuntar"*"releases/20261101090000"* ]]
}

@test "crear-base.sh --simular no cambia nada" {
  crear_app_falsa demo
  sin_cambios "$RAIZ_REPO/postgres/crear-base.sh" --simular demo
  [ "$status" -eq 0 ]
  [[ $output == *"crear el usuario demo"* ]]
  [[ $output == *"DATABASE_URL"* ]]
}

@test "respaldo-postgres.sh --simular no cambia nada" {
  mkdir -p "$AUTOALOJADO_RAIZ/var/backups/postgres/app_demo"
  for d in 01 02 03 04 05 06 07 08 09; do
    : > "$AUTOALOJADO_RAIZ/var/backups/postgres/app_demo/app_demo_202611${d}-031500.dump"
  done
  sin_cambios "$RAIZ_REPO/postgres/respaldo-postgres.sh" --simular
  [ "$status" -eq 0 ]
  [[ $output == *"pg_dump -U postgres -Fc -Z 6 app_demo"* ]]
  # Del 1 al 9 de noviembre: se borra solo el 2; el 1 queda como semanal
  # (es domingo y es el último de su semana).
  [[ $output == *"[simular] rm -f "*"app_demo_20261102-031500.dump"* ]]
  [[ $output != *"rm -f "*"app_demo_20261101-031500.dump"* ]]
}

@test "respaldo-postgres.sh --instalar-timer --simular no cambia nada" {
  sin_cambios "$RAIZ_REPO/postgres/respaldo-postgres.sh" --instalar-timer --simular
  [ "$status" -eq 0 ]
  [[ $output == *"respaldo-postgres.timer"* ]]
}

@test "restaurar-postgres.sh --simular no cambia nada" {
  mkdir -p "$AUTOALOJADO_RAIZ/var/backups/postgres/demo"
  echo "contenido" > "$AUTOALOJADO_RAIZ/var/backups/postgres/demo/demo_20261129-031500.dump"
  crear_stub docker '
case "$*" in
  *inspect*) echo healthy ;;
  *"-tAc SELECT 1 FROM pg_database"*) echo 1 ;;
esac'
  sin_cambios "$RAIZ_REPO/postgres/restaurar-postgres.sh" --simular --si \
    "$AUTOALOJADO_RAIZ/var/backups/postgres/demo/demo_20261129-031500.dump"
  [ "$status" -eq 0 ]
  [[ $output == *"pg_restore --clean"* ]]
}

# app_con_sqlite: app demo con shared/datos, una base (solo la cabecera, para no
# depender de sqlite3) y una foto.
app_con_sqlite() {
  crear_app_falsa demo
  local dir="$AUTOALOJADO_RAIZ/srv/apps/demo"
  echo 'COMPARTIDOS="datos"' >> "$dir/app.conf"
  mkdir -p "$dir/shared/datos"
  printf 'SQLite format 3\000' > "$dir/shared/datos/app.db"
  echo jpg > "$dir/shared/datos/foto.jpg"
}

@test "respaldo-archivos.sh --simular no cambia nada" {
  app_con_sqlite
  mkdir -p "$AUTOALOJADO_RAIZ/var/backups/archivos/demo"
  for d in 01 02 03; do
    : > "$AUTOALOJADO_RAIZ/var/backups/archivos/demo/demo_202611${d}-034500.tar.gz"
  done
  export RESPALDOS_ARCHIVOS_DIARIOS=1 RESPALDOS_ARCHIVOS_SEMANALES=0
  sin_cambios "$RAIZ_REPO/archivos/respaldo-archivos.sh" --simular demo
  [ "$status" -eq 0 ]
  [[ $output == *"bases SQLite: datos/app.db"* ]]
  [[ $output == *"[simular] sqlite3 "*"datos/app.db .backup"* ]]
  [[ $output == *"[simular] tar -czf "*"demo_"*".tar.gz"* ]]
  [[ $output == *"[simular] rm -f "*"demo_20261101-034500.tar.gz"* ]]
  [[ $output == *"Fue una simulación"* ]]
}

@test "respaldo-archivos.sh --instalar-timer --simular no cambia nada" {
  app_con_sqlite
  sin_cambios "$RAIZ_REPO/archivos/respaldo-archivos.sh" --instalar-timer --simular demo
  [ "$status" -eq 0 ]
  [[ $output == *"respaldo-archivos-demo.timer"* ]]
}

@test "restaurar-archivos.sh --simular no cambia nada" {
  app_con_sqlite
  local resp="$AUTOALOJADO_RAIZ/var/backups/archivos/demo" fuente="$BATS_TEST_TMPDIR/fuente"
  mkdir -p "$resp" "$fuente/datos"
  echo jpg > "$fuente/datos/foto.jpg"
  printf 'APP=demo\nFECHA=20261206-034500\nCARPETAS="datos"\nENV=0\n' > "$fuente/.respaldo.conf"
  tar -czf "$resp/demo_20261206-034500.tar.gz" -C "$fuente" .respaldo.conf datos
  sin_cambios "$RAIZ_REPO/archivos/restaurar-archivos.sh" --simular --si demo
  [ "$status" -eq 0 ]
  [[ $output == *"[simular] pm2 stop demo"* ]]
  [[ $output == *"[simular] apartar shared/datos como shared/datos.antes-de-restaurar-"* ]]
  [[ $output == *"[simular] pm2 restart demo"* ]]
  [[ $output == *"Fue una simulación"* ]]
}

@test "estado.sh --simular no cambia nada" {
  crear_app_falsa demo
  sin_cambios "$RAIZ_REPO/estado.sh" --simular
  # estado puede terminar en 1 si encuentra problemas; lo que importa es que no escriba.
  [ "$status" -le 1 ]
}

@test "la comprobación sí detecta archivos nuevos y llamadas que cambian algo" {
  if sin_cambios touch "$AUTOALOJADO_RAIZ/etc/nuevo"; then
    echo "no detectó el archivo nuevo"
    return 1
  fi
  rm -f "$AUTOALOJADO_RAIZ/etc/nuevo"
  if sin_cambios systemctl restart nginx; then
    echo "no detectó la llamada a systemctl"
    return 1
  fi
}
