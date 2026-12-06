#!/usr/bin/env bash
# Respalda las carpetas compartidas de una app (shared/<carpeta>) en un .tar.gz.
# Las bases SQLite se copian en caliente con «sqlite3 .backup», nunca tal cual.
set -euo pipefail

DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/comun.sh
source "$DIR/lib/comun.sh"

uso() {
  cat <<EOF
Uso: sudo ./archivos/respaldo-archivos.sh [opciones] <app>

Guarda las carpetas compartidas de la app (las de --compartir en nueva-app.sh,
anotadas en COMPARTIDOS de app.conf) en
$DIR_RESPALDOS_ARCHIVOS/<app>/<app>_AAAAMMDD-HHMMSS.tar.gz

Cada base SQLite que encuentra (*.db, *.sqlite, *.sqlite3 que empiecen con
«SQLite format 3») se copia con sqlite3 .backup, que funciona con la app
corriendo y en modo WAL, y se revisa con PRAGMA integrity_check. Si una base
falla, no se guarda el respaldo y no se borra ninguno de los anteriores.
shared/.env no se incluye salvo que pidas --con-env.

Conserva el más reciente de cada uno de los últimos $RESPALDOS_ARCHIVOS_DIARIOS días y el más
reciente de cada una de las últimas $RESPALDOS_ARCHIVOS_SEMANALES semanas
(RESPALDOS_ARCHIVOS_DIARIOS y RESPALDOS_ARCHIVOS_SEMANALES en /etc/autoalojado.conf).

Si RCLONE_DESTINO está puesto y rclone está instalado, copia los respaldos de
la app a <RCLONE_DESTINO>/archivos/<app>.

Opciones:
  --con-env          incluir también shared/.env (tiene secretos)
  --lista            mostrar los respaldos que hay de la app y salir
  --instalar-timer   instalar el timer de systemd que lo corre cada día y salir
  --horario HORARIO  horario del timer (por defecto "*-*-* 03:45:00")
  --quitar-timer     desactivar y borrar el timer de la app
  --simular          mostrar lo que haría sin cambiar nada
  --ayuda            mostrar esta ayuda

Ejemplo:
  sudo ./archivos/respaldo-archivos.sh --instalar-timer contesta
EOF
}

ACCION=respaldar
CON_ENV=0
HORARIO="*-*-* 03:45:00"
POSICIONALES=()
while (( $# )); do
  case $1 in
    --con-env) CON_ENV=1; shift ;;
    --lista) ACCION=listar; shift ;;
    --instalar-timer) ACCION=instalar; shift ;;
    --horario) requerir_valor "$1" "${2-}"; HORARIO=$2; shift 2 ;;
    --quitar-timer) ACCION=quitar; shift ;;
    --simular) SIMULAR=1; shift ;;
    --ayuda|-h) uso; exit 0 ;;
    --*) uso_incorrecto "opción desconocida: $1" ;;
    *) POSICIONALES+=("$1"); shift ;;
  esac
done
if (( ${#POSICIONALES[@]} != 1 )); then
  uso_incorrecto "se espera el nombre de la app"
fi
APP=${POSICIONALES[0]}
validar_nombre_app "$APP" || exit 2
cargar_app "$APP"
for n in "$RESPALDOS_ARCHIVOS_DIARIOS" "$RESPALDOS_ARCHIVOS_SEMANALES"; do
  if [[ ! $n =~ ^[0-9]+$ ]]; then
    morir "RESPALDOS_ARCHIVOS_DIARIOS y RESPALDOS_ARCHIVOS_SEMANALES tienen que ser números (hay \"$n\")" 2
  fi
done
if (( RESPALDOS_ARCHIVOS_DIARIOS < 1 )); then
  morir "RESPALDOS_ARCHIVOS_DIARIOS tiene que ser al menos 1" 2
fi

requerir_root
if (( SIMULAR )); then
  info "Modo simulación: no se cambia nada."
fi

U=$USUARIO_DESPLIEGUE
SHARED="$APP_DIR/shared"
DESTINO="$DIR_RESPALDOS_ARCHIVOS/$APP"
UNIDAD="respaldo-archivos-$APP"
SERVICIO="$DIR_SYSTEMD/$UNIDAD.service"
TIMER="$DIR_SYSTEMD/$UNIDAD.timer"

# respaldos_de_app: los respaldos de la app, del más viejo al más nuevo.
respaldos_de_app() {
  local f
  for f in "$DESTINO/${APP}"_*.tar.gz; do
    if [[ -f $f ]] && fecha_de_respaldo "$f" >/dev/null; then
      printf '%s\n' "$f"
    fi
  done
}

# --- Lista --------------------------------------------------------------------

if [[ $ACCION == listar ]]; then
  mapfile -t LISTA < <(respaldos_de_app)
  if (( ${#LISTA[@]} == 0 )); then
    info "no hay respaldos de $APP en $DESTINO"
    exit 0
  fi
  paso "Respaldos de $APP en $DESTINO"
  for f in "${LISTA[@]}"; do
    printf '    %s  %s\n' "$(basename "$f")" "$(du -h "$f" | cut -f1)"
  done
  exit 0
fi

# --- Timer --------------------------------------------------------------------

if [[ $ACCION == instalar ]]; then
  if [[ $HORARIO == *$'\n'* ]]; then
    uso_incorrecto "horario no válido"
  fi
  if command -v systemd-analyze >/dev/null 2>&1 && ! systemd-analyze calendar "$HORARIO" >/dev/null 2>&1; then
    uso_incorrecto "systemd no entiende el horario \"$HORARIO\" (ejemplo: \"*-*-* 03:45:00\")"
  fi
  paso "Timer de respaldos de archivos de $APP ($HORARIO)"
  crear_dir "$DIR_SYSTEMD" 755
  CONTENIDO=$(rellenar_plantilla "$DIR_PLANTILLAS/respaldo-archivos.service" \
    NOMBRE="$APP" SCRIPT_RESPALDO="$DIR/archivos/respaldo-archivos.sh") || exit 1
  escribir_archivo "$SERVICIO" 644 root:root <<<"$CONTENIDO"
  CONTENIDO=$(rellenar_plantilla "$DIR_PLANTILLAS/respaldo-archivos.timer" \
    NOMBRE="$APP" HORARIO="$HORARIO") || exit 1
  escribir_archivo "$TIMER" 644 root:root <<<"$CONTENIDO"
  ejecutar systemctl daemon-reload
  ejecutar systemctl enable --now "$UNIDAD.timer"
  listo "instalado. Para respaldar ahora: sudo systemctl start $UNIDAD.service"
  info "Para ver cómo le fue: journalctl -u $UNIDAD.service"
  exit 0
fi

if [[ $ACCION == quitar ]]; then
  paso "Quitar el timer de respaldos de archivos de $APP"
  if [[ -f $TIMER ]]; then
    ejecutar systemctl disable --now "$UNIDAD.timer"
  fi
  for f in "$TIMER" "$SERVICIO"; do
    if [[ -f $f ]]; then
      ejecutar rm -f "$f"
    fi
  done
  ejecutar systemctl daemon-reload
  listo "timer quitado; los respaldos que ya existen se quedan"
  exit 0
fi

# --- Qué se respalda ----------------------------------------------------------

requerir_comando tar gzip

paso "Qué se respalda de $APP"
read -ra DECLARADAS <<<"$APP_COMPARTIDOS"
CARPETAS=()
for carpeta in "${DECLARADAS[@]}"; do
  if [[ -d $SHARED/$carpeta ]]; then
    CARPETAS+=("$carpeta")
  else
    aviso "no existe shared/$carpeta; la salto"
  fi
done
INCLUIR=("${CARPETAS[@]}")
if (( CON_ENV )); then
  if [[ -f $SHARED/.env ]]; then
    INCLUIR+=(.env)
  else
    aviso "no existe shared/.env; respaldo sin él"
    CON_ENV=0
  fi
fi
if (( ${#INCLUIR[@]} == 0 )); then
  if (( ${#DECLARADAS[@]} == 0 )); then
    morir "la app $APP no tiene carpetas compartidas. Decláralas con: sudo ./nueva-app.sh --compartir \"datos\" ..." 2
  fi
  morir "no hay nada que respaldar en $SHARED"
fi
info "carpetas: ${CARPETAS[*]:-ninguna}"
if (( CON_ENV )); then
  info "incluye shared/.env"
fi

# es_sqlite <archivo>: 0 si el archivo empieza con la cabecera de SQLite.
es_sqlite() {
  [[ $(LC_ALL=C head -c 15 "$1" 2>/dev/null) == "SQLite format 3" ]]
}

BASES=()
for carpeta in "${CARPETAS[@]}"; do
  while IFS= read -r -d '' f; do
    if es_sqlite "$f"; then
      BASES+=("${f#"$SHARED"/}")
    fi
  done < <(find "$SHARED/$carpeta" -type f \( -name '*.db' -o -name '*.sqlite' -o -name '*.sqlite3' \) -print0 | LC_ALL=C sort -z)
done
if (( ${#BASES[@]} > 0 )); then
  info "bases SQLite: ${BASES[*]}"
  requerir_comando sqlite3
else
  info "no hay bases SQLite"
fi

# --- Copia de las bases -------------------------------------------------------

FECHA=$(date +%Y%m%d-%H%M%S)
ARCHIVO="$DESTINO/${APP}_$FECHA.tar.gz"
PARCIAL="$ARCHIVO.parcial"
TEMPORAL=""

# shellcheck disable=SC2317  # se llama desde trap
limpiar() {
  if [[ -n $TEMPORAL && -d $TEMPORAL ]]; then
    rm -rf "$TEMPORAL"
  fi
  rm -f "$PARCIAL"
}
trap limpiar EXIT

crear_dir "$DIR_RESPALDOS_ARCHIVOS" 700 root:root
crear_dir "$DESTINO" 700 root:root

FALLOS=0
if (( ${#BASES[@]} > 0 )); then
  paso "Copia de las bases SQLite"
fi
if (( SIMULAR )); then
  for base in "${BASES[@]}"; do
    simulado "sqlite3 $SHARED/$base .backup <copia> y PRAGMA integrity_check"
  done
elif (( ${#BASES[@]} > 0 )); then
  # La carpeta temporal va junto a la app (mismo disco) y es del usuario de
  # despliegue: sqlite3 corre como él para no dejar archivos -wal o -shm de root.
  TEMPORAL=$(mktemp -d "$APP_DIR/.respaldo-archivos.XXXXXX")
  ajustar "$TEMPORAL" 700 "$U:$U"
  i=0
  for base in "${BASES[@]}"; do
    i=$((i + 1))
    if ! (cd "$TEMPORAL" && como_usuario "$U" sqlite3 -cmd ".timeout 15000" "$SHARED/$base" ".backup '$i.db'"); then
      error "sqlite3 no pudo copiar $base"
      FALLOS=$((FALLOS + 1))
      continue
    fi
    revision=$( { cd "$TEMPORAL" && como_usuario "$U" sqlite3 "$i.db" "PRAGMA integrity_check"; } 2>&1) || true
    if [[ $revision != ok ]]; then
      error "la copia de $base no pasó PRAGMA integrity_check:"
      while IFS= read -r linea; do info "$linea"; done < <(head -n 10 <<<"$revision")
      FALLOS=$((FALLOS + 1))
      continue
    fi
    mkdir -p "$(dirname "$TEMPORAL/.sqlite/$base")"
    mv "$TEMPORAL/$i.db" "$TEMPORAL/.sqlite/$base"
    listo "$base ($(du -h "$TEMPORAL/.sqlite/$base" | cut -f1), integrity_check ok)"
  done
fi
if (( FALLOS > 0 )); then
  morir "no guardé el respaldo: $FALLOS base(s) SQLite con problemas. Los respaldos anteriores siguen intactos."
fi

# --- Archivo .tar.gz ----------------------------------------------------------

paso "Respaldo en $ARCHIVO"
MANIFIESTO="# Respaldo de archivos de autoalojado. Lo lee restaurar-archivos.sh.
APP=$APP
FECHA=$FECHA
CARPETAS=\"${CARPETAS[*]}\"
ENV=$CON_ENV
BASES_SQLITE=${#BASES[@]}"

# Las bases vivas y sus -wal, -shm y -journal se excluyen; en su lugar entran
# las copias de .sqlite/, que tar guarda con el nombre original (--transform).
# Las exclusiones se comparan con el nombre antes de transformarlo.
EXCLUIR=()
COPIAS=()
for base in "${BASES[@]}"; do
  for sufijo in "" -wal -shm -journal; do
    EXCLUIR+=("--exclude=$base$sufijo")
  done
  COPIAS+=(".sqlite/$base")
done

if (( SIMULAR )); then
  simulado "tar -czf $ARCHIVO -C $SHARED ${INCLUIR[*]} (con las copias de las bases en lugar de las vivas)"
else
  if [[ -z $TEMPORAL ]]; then
    TEMPORAL=$(mktemp -d "$APP_DIR/.respaldo-archivos.XXXXXX")
  fi
  printf '%s\n' "$MANIFIESTO" > "$TEMPORAL/.respaldo.conf"
  codigo=0
  ( umask 077
    tar -czf "$PARCIAL" --anchored --no-wildcards "${EXCLUIR[@]}" \
      -C "$SHARED" "${INCLUIR[@]}" \
      -C "$TEMPORAL" --no-recursion --transform='s,^\.sqlite/,,SH' .respaldo.conf "${COPIAS[@]}"
  ) || codigo=$?
  if (( codigo == 1 )); then
    aviso "algunos archivos cambiaron mientras se copiaban (tar terminó con código 1); el respaldo se guarda igual"
  elif (( codigo != 0 )); then
    morir "tar falló con código $codigo; no guardé el respaldo"
  fi
  if ! gzip -t "$PARCIAL" 2>/dev/null || ! tar -tzf "$PARCIAL" 2>/dev/null | grep -x '\.respaldo\.conf' >/dev/null; then
    morir "el archivo quedó dañado; no guardé el respaldo"
  fi
  mv -f "$PARCIAL" "$ARCHIVO"
  ajustar "$ARCHIVO" 600 root:root
  listo "$(basename "$ARCHIVO") ($(du -h "$ARCHIVO" | cut -f1))"
fi

# --- Rotación -----------------------------------------------------------------

paso "Rotación ($RESPALDOS_ARCHIVOS_DIARIOS diarios, $RESPALDOS_ARCHIVOS_SEMANALES semanales)"
mapfile -t ARCHIVOS < <(respaldos_de_app)
if (( SIMULAR )); then
  ARCHIVOS+=("$ARCHIVO")
fi
BORRADOS=0
while IFS= read -r viejo; do
  [[ -n $viejo ]] || continue
  ejecutar rm -f "$viejo"
  BORRADOS=$((BORRADOS + 1))
done < <(respaldos_a_borrar "$RESPALDOS_ARCHIVOS_DIARIOS" "$RESPALDOS_ARCHIVOS_SEMANALES" "${ARCHIVOS[@]}")
listo "$BORRADOS respaldo(s) viejo(s) borrado(s)"

# --- Copia fuera del servidor -------------------------------------------------

FALLOS=0
if [[ -n $RCLONE_DESTINO ]]; then
  paso "Copia con rclone a $RCLONE_DESTINO/archivos/$APP"
  if ! command -v rclone >/dev/null 2>&1; then
    error "RCLONE_DESTINO está puesto pero rclone no está instalado (sudo apt install rclone)"
    FALLOS=$((FALLOS + 1))
  elif ejecutar rclone copy --include '*.tar.gz' "$DESTINO" "$RCLONE_DESTINO/archivos/$APP"; then
    listo "copiado"
  else
    error "rclone no pudo copiar los respaldos"
    FALLOS=$((FALLOS + 1))
  fi
fi

if (( FALLOS > 0 )); then
  morir "terminó con $FALLOS error(es)"
fi
paso "Listo"
if (( SIMULAR )); then
  info "Fue una simulación; no se cambió nada."
fi
