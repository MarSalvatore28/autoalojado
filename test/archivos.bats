#!/usr/bin/env bats
# respaldo-archivos.sh y restaurar-archivos.sh sobre un servidor de mentira,
# con bases SQLite de verdad.

setup() {
  load ayudante
  preparar_raiz_falsa
  if ! command -v sqlite3 >/dev/null 2>&1; then
    skip "falta sqlite3 (sudo apt install sqlite3)"
  fi
  crear_app_falsa demo 3001
  APP="$AUTOALOJADO_RAIZ/srv/apps/demo"
  RESP="$AUTOALOJADO_RAIZ/var/backups/archivos/demo"
  BASE="$APP/shared/datos/app.db"
  echo 'COMPARTIDOS="datos uploads"' >> "$APP/app.conf"
  mkdir -p "$APP/shared/datos/fotos" "$APP/shared/uploads"
  sqlite3 "$BASE" "PRAGMA journal_mode=WAL; CREATE TABLE t(x); INSERT INTO t VALUES('uno'), ('dos');" >/dev/null
  echo jpg > "$APP/shared/datos/fotos/a.jpg"
  echo hola > "$APP/shared/uploads/x.txt"
  RESPALDO="$RAIZ_REPO/archivos/respaldo-archivos.sh"
  RESTAURAR="$RAIZ_REPO/archivos/restaurar-archivos.sh"
}

teardown() {
  if [[ -n ${ESCRITOR-} ]]; then
    exec 4>&- 2>/dev/null || true
    kill "$ESCRITOR" 2>/dev/null || true
  fi
}

# filas <base>: los valores de la tabla t separados por coma.
filas() {
  sqlite3 "$1" "SELECT group_concat(x, ',') FROM (SELECT x FROM t ORDER BY rowid)"
}

ultimo_respaldo() {
  find "$RESP" -maxdepth 1 -name 'demo_*.tar.gz' | LC_ALL=C sort | tail -n 1
}

cuantos_respaldos() {
  find "$RESP" -maxdepth 1 -name 'demo_*.tar.gz' | wc -l | tr -d ' '
}

# extraer <archivo> -> carpeta con el contenido del respaldo
extraer() {
  local destino="$BATS_TEST_TMPDIR/extraido"
  rm -rf "$destino"
  mkdir -p "$destino"
  tar -xzf "$1" -C "$destino"
  printf '%s\n' "$destino"
}

# danar <base>: deja páginas sin usar, que PRAGMA integrity_check reporta.
danar() {
  sqlite3 "$1" >/dev/null <<'EOF'
CREATE TABLE relleno(y);
CREATE INDEX relleno_y ON relleno(y);
WITH RECURSIVE n(k) AS (SELECT 1 UNION ALL SELECT k + 1 FROM n WHERE k < 300)
  INSERT INTO relleno SELECT randomblob(60) FROM n;
.dbconfig defensive off
PRAGMA writable_schema = ON;
DELETE FROM sqlite_master WHERE name = 'relleno_y';
EOF
}

# huella_shared: rutas y contenido de shared/, para ver que no cambió.
huella_shared() {
  (
    cd "$APP/shared"
    find . | LC_ALL=C sort
    find . -type f -exec md5sum {} + | LC_ALL=C sort
  )
}

# --- Respaldo -----------------------------------------------------------------

@test "respalda las carpetas compartidas con una copia de la base, sin .env ni -wal" {
  run "$RESPALDO" demo
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(cuantos_respaldos)" -eq 1 ]
  archivo=$(ultimo_respaldo)
  [[ $(basename "$archivo") =~ ^demo_[0-9]{8}-[0-9]{6}\.tar\.gz$ ]]
  [ "$(stat -c %a "$archivo")" = 600 ]
  [ "$(stat -c %a "$RESP")" = 700 ]
  miembros=$(tar -tzf "$archivo")
  grep -qx 'datos/app.db' <<<"$miembros"
  grep -qx 'datos/fotos/a.jpg' <<<"$miembros"
  grep -qx 'uploads/x.txt' <<<"$miembros"
  grep -qx '.respaldo.conf' <<<"$miembros"
  run ! grep -E '(^|/)\.env$|-wal$|-shm$|^\.sqlite' <<<"$miembros"
  d=$(extraer "$archivo")
  [ "$(filas "$d/datos/app.db")" = "uno,dos" ]
  [ "$(sqlite3 "$d/datos/app.db" "PRAGMA integrity_check")" = ok ]
  grep -qx 'APP=demo' "$d/.respaldo.conf"
  grep -qx 'CARPETAS="datos uploads"' "$d/.respaldo.conf"
  # No quedan temporales.
  run ! compgen -G "$APP/.respaldo-archivos.*"
  run ! compgen -G "$RESP/*.parcial"
}

@test "con un escritor abierto copia lo confirmado que sigue en el WAL y no lo pendiente" {
  mkfifo "$BATS_TEST_TMPDIR/entrada"
  sqlite3 "$BASE" < "$BATS_TEST_TMPDIR/entrada" > "$BATS_TEST_TMPDIR/escritor.log" 2>&1 3>&- &
  ESCRITOR=$!
  exec 4> "$BATS_TEST_TMPDIR/entrada"
  printf '%s\n' "PRAGMA wal_autocheckpoint = 0;" "INSERT INTO t VALUES('en-wal');" \
    "BEGIN;" "INSERT INTO t VALUES('sin-confirmar');" >&4
  for _ in $(seq 50); do
    if [ "$(filas "$BASE")" = "uno,dos,en-wal" ]; then break; fi
    sleep 0.1
  done
  [ "$(filas "$BASE")" = "uno,dos,en-wal" ]
  # La fila confirmada todavía no llegó al archivo .db: está solo en el WAL.
  run ! grep -aq en-wal "$BASE"
  grep -aq en-wal "$BASE-wal"

  run "$RESPALDO" demo
  echo "$output"
  [ "$status" -eq 0 ]
  d=$(extraer "$(ultimo_respaldo)")
  [ "$(filas "$d/datos/app.db")" = "uno,dos,en-wal" ]
  [ "$(sqlite3 "$d/datos/app.db" "PRAGMA integrity_check")" = ok ]

  # El escritor siguió como si nada y puede confirmar.
  printf '%s\n' "COMMIT;" >&4
  for _ in $(seq 50); do
    if [ "$(filas "$BASE")" = "uno,dos,en-wal,sin-confirmar" ]; then break; fi
    sleep 0.1
  done
  [ "$(filas "$BASE")" = "uno,dos,en-wal,sin-confirmar" ]
  exec 4>&-
  wait "$ESCRITOR" || true
  ESCRITOR=""
}

@test "--con-env incluye shared/.env" {
  run "$RESPALDO" --con-env demo
  [ "$status" -eq 0 ]
  tar -tzf "$(ultimo_respaldo)" | grep -qx '.env'
  d=$(extraer "$(ultimo_respaldo)")
  grep -qx 'ENV=1' "$d/.respaldo.conf"
}

@test "un .db que no es SQLite se guarda tal cual" {
  echo "no soy una base" > "$APP/shared/uploads/notas.db"
  run "$RESPALDO" demo
  [ "$status" -eq 0 ]
  d=$(extraer "$(ultimo_respaldo)")
  [ "$(cat "$d/uploads/notas.db")" = "no soy una base" ]
}

@test "una base dañada hace fallar el respaldo y no borra los anteriores" {
  danar "$BASE"
  mkdir -p "$RESP"
  for d in 01 02 03; do
    : > "$RESP/demo_202611${d}-034500.tar.gz"
  done
  export RESPALDOS_ARCHIVOS_DIARIOS=1 RESPALDOS_ARCHIVOS_SEMANALES=0
  run "$RESPALDO" demo
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output == *"integrity_check"* ]]
  [[ $output == *"no guardé el respaldo"* ]]
  [ "$(cuantos_respaldos)" -eq 3 ]
  run ! compgen -G "$APP/.respaldo-archivos.*"
  run ! compgen -G "$RESP/*.parcial"
}

@test "rotación: por defecto quedan los 14 días más recientes" {
  export RESPALDOS_ARCHIVOS_SEMANALES=0
  mkdir -p "$RESP"
  for i in $(seq 1 20); do
    : > "$RESP/demo_$(date -d "today - $i days" +%Y%m%d)-034500.tar.gz"
  done
  : > "$RESP/copia-manual.tar.gz"
  run "$RESPALDO" demo
  echo "$output"
  [ "$status" -eq 0 ]
  [[ $output == *"Rotación (14 diarios"* ]]
  [ "$(cuantos_respaldos)" -eq 14 ]
  [ -f "$RESP/demo_$(date -d "today - 13 days" +%Y%m%d)-034500.tar.gz" ]
  [ ! -e "$RESP/demo_$(date -d "today - 14 days" +%Y%m%d)-034500.tar.gz" ]
  [ -f "$RESP/copia-manual.tar.gz" ]
}

@test "--lista muestra los respaldos de la app" {
  run "$RESPALDO" --lista demo
  [ "$status" -eq 0 ]
  [[ $output == *"no hay respaldos de demo"* ]]
  run "$RESPALDO" demo
  [ "$status" -eq 0 ]
  run "$RESPALDO" --lista demo
  [ "$status" -eq 0 ]
  [[ $output == *"$(basename "$(ultimo_respaldo)")"* ]]
}

@test "sin carpetas compartidas falla con un mensaje claro" {
  echo 'COMPARTIDOS=""' >> "$APP/app.conf"
  run "$RESPALDO" demo
  [ "$status" -eq 2 ]
  [[ $output == *"no tiene carpetas compartidas"* ]]
  [[ $output == *"--compartir"* ]]
}

@test "una app que no existe es un error de uso" {
  run "$RESPALDO" no-existe
  [ "$status" -eq 2 ]
  [[ $output == *"no existe la app no-existe"* ]]
}

@test "--instalar-timer escribe el servicio y el timer de la app; --quitar-timer los borra" {
  SYSTEMD="$AUTOALOJADO_RAIZ/etc/systemd/system"
  run "$RESPALDO" --instalar-timer demo
  echo "$output"
  [ "$status" -eq 0 ]
  grep -qx "ExecStart=$RAIZ_REPO/archivos/respaldo-archivos.sh demo" "$SYSTEMD/respaldo-archivos-demo.service"
  grep -qx 'OnCalendar=\*-\*-\* 03:45:00' "$SYSTEMD/respaldo-archivos-demo.timer"
  grep -qx 'Persistent=true' "$SYSTEMD/respaldo-archivos-demo.timer"
  grep -q '^RandomizedDelaySec=' "$SYSTEMD/respaldo-archivos-demo.timer"
  grep -qx 'systemctl enable --now respaldo-archivos-demo.timer' "$LLAMADAS"

  run "$RESPALDO" --instalar-timer --horario '*-*-* 04:10:00' demo
  [ "$status" -eq 0 ]
  grep -qx 'OnCalendar=\*-\*-\* 04:10:00' "$SYSTEMD/respaldo-archivos-demo.timer"

  run "$RESPALDO" --quitar-timer demo
  [ "$status" -eq 0 ]
  [ ! -e "$SYSTEMD/respaldo-archivos-demo.timer" ]
  [ ! -e "$SYSTEMD/respaldo-archivos-demo.service" ]
  grep -qx 'systemctl disable --now respaldo-archivos-demo.timer' "$LLAMADAS"
}

# --- Restauración -------------------------------------------------------------

@test "ida y vuelta: restaura, aparta lo que había, reinicia la app y prueba la salud" {
  run "$RESPALDO" demo
  [ "$status" -eq 0 ]
  sqlite3 "$BASE" "INSERT INTO t VALUES('despues')"
  rm "$APP/shared/datos/fotos/a.jpg"
  echo nuevo > "$APP/shared/uploads/nuevo.txt"
  echo 'SECRETO=otro' > "$APP/shared/.env"
  : > "$LLAMADAS"

  run "$RESTAURAR" --si demo
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(filas "$BASE")" = "uno,dos" ]
  [ "$(sqlite3 "$BASE" "PRAGMA integrity_check")" = ok ]
  [ -f "$APP/shared/datos/fotos/a.jpg" ]
  [ ! -e "$APP/shared/uploads/nuevo.txt" ]
  # .env no venía en el respaldo: no se toca.
  grep -qx 'SECRETO=otro' "$APP/shared/.env"
  [ "$(stat -c %a "$APP/shared/datos")" = 750 ]

  # Lo que había quedó apartado.
  apartadas=("$APP"/shared/datos.antes-de-restaurar-*)
  [ "${#apartadas[@]}" -eq 1 ]
  [ "$(filas "${apartadas[0]}/app.db")" = "uno,dos,despues" ]
  [ ! -e "${apartadas[0]}/fotos/a.jpg" ]
  [ -f "$APP"/shared/uploads.antes-de-restaurar-*/nuevo.txt ]

  # pm2: primero se detiene y después se reinicia; luego la prueba de salud.
  [ "$(grep '^pm2 ' "$LLAMADAS" | tr '\n' '|')" = "pm2 stop demo|pm2 restart demo|" ]
  grep -q '^curl .*127.0.0.1:3001/salud' "$LLAMADAS"
  grep -q 'restaurados datos uploads desde demo_' "$APP/despliegues.log"
  run ! compgen -G "$APP/.restaurar-archivos.*"
}

@test "--sin-copia no deja lo que había" {
  run "$RESPALDO" demo
  [ "$status" -eq 0 ]
  sqlite3 "$BASE" "INSERT INTO t VALUES('despues')"
  run "$RESTAURAR" --si --sin-copia demo
  [ "$status" -eq 0 ]
  [ "$(filas "$BASE")" = "uno,dos" ]
  run ! compgen -G "$APP/shared/*.antes-de-restaurar-*"
}

@test "por defecto restaura el más reciente; también el que se indique por nombre" {
  run "$RESPALDO" demo
  [ "$status" -eq 0 ]
  mv "$(ultimo_respaldo)" "$RESP/demo_20260101-000000.tar.gz"
  sqlite3 "$BASE" "INSERT INTO t VALUES('tres')"
  run "$RESPALDO" demo
  [ "$status" -eq 0 ]
  sqlite3 "$BASE" "INSERT INTO t VALUES('cuatro')"

  run "$RESTAURAR" --si --sin-copia demo
  [ "$status" -eq 0 ]
  [ "$(filas "$BASE")" = "uno,dos,tres" ]

  run "$RESTAURAR" --si --sin-copia demo demo_20260101-000000.tar.gz
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(filas "$BASE")" = "uno,dos" ]
}

@test "--con-env: también restaura shared/.env con permisos 600" {
  run "$RESPALDO" --con-env demo
  [ "$status" -eq 0 ]
  echo 'SECRETO=otro' > "$APP/shared/.env"
  run "$RESTAURAR" --si demo
  [ "$status" -eq 0 ]
  grep -qx 'SECRETO=x' "$APP/shared/.env"
  [ "$(stat -c %a "$APP/shared/.env")" = 600 ]
  grep -qx 'SECRETO=otro' "$APP"/shared/.env.antes-de-restaurar-*
}

@test "un respaldo con una base dañada no se restaura y la app no se detiene" {
  run "$RESPALDO" demo
  [ "$status" -eq 0 ]
  d=$(extraer "$(ultimo_respaldo)")
  danar "$d/datos/app.db"
  tar -czf "$RESP/demo_20991231-000000.tar.gz" -C "$d" .respaldo.conf datos uploads
  antes=$(huella_shared)
  : > "$LLAMADAS"
  run "$RESTAURAR" --si demo
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output == *"integrity_check"* ]]
  [[ $output == *"no cambié nada"* ]]
  [ "$(huella_shared)" = "$antes" ]
  run ! grep -q '^pm2 ' "$LLAMADAS"
  run ! compgen -G "$APP/.restaurar-archivos.*"
}

@test "si la app no responde después de restaurar, termina con error y dice cómo volver" {
  run "$RESPALDO" demo
  [ "$status" -eq 0 ]
  touch "$BATS_TEST_TMPDIR/salud-falla"
  run "$RESTAURAR" --si demo
  echo "$output"
  [ "$status" -eq 1 ]
  [[ $output == *"no responde"* ]]
  [[ $output == *"datos.antes-de-restaurar-"* ]]
}

@test "sin confirmación y sin terminal no restaura nada" {
  run "$RESPALDO" demo
  [ "$status" -eq 0 ]
  sqlite3 "$BASE" "INSERT INTO t VALUES('despues')"
  antes=$(huella_shared)
  : > "$LLAMADAS"
  run "$RESTAURAR" demo < /dev/null
  [ "$status" -eq 1 ]
  [[ $output == *"--si"* ]]
  [ "$(huella_shared)" = "$antes" ]
  run ! grep -q '^pm2 ' "$LLAMADAS"
}

@test "no restaura el respaldo de otra app ni un archivo cualquiera" {
  run "$RESPALDO" demo
  [ "$status" -eq 0 ]
  crear_app_falsa otra 3002
  mkdir -p "$AUTOALOJADO_RAIZ/var/backups/archivos/otra"
  cp "$(ultimo_respaldo)" "$AUTOALOJADO_RAIZ/var/backups/archivos/otra/otra_20261201-000000.tar.gz"
  run "$RESTAURAR" --si otra
  [ "$status" -eq 2 ]
  [[ $output == *'es de la app "demo"'* ]]

  echo "no soy un tar" > "$BATS_TEST_TMPDIR/cualquiera.tar.gz"
  run "$RESTAURAR" --si demo "$BATS_TEST_TMPDIR/cualquiera.tar.gz"
  [ "$status" -eq 1 ]
  [[ $output == *"dañado"* ]]
}

@test "sin respaldos lo dice" {
  run "$RESTAURAR" --si demo
  [ "$status" -eq 2 ]
  [[ $output == *"no hay respaldos de demo"* ]]
}
