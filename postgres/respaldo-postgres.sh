#!/usr/bin/env bash
# Respalda cada base del contenedor de Postgres con pg_dump, borra los respaldos
# que ya no hacen falta y, si está configurado, copia todo con rclone.
set -euo pipefail

DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/comun.sh
source "$DIR/lib/comun.sh"

uso() {
  cat <<EOF
Uso: sudo ./postgres/respaldo-postgres.sh [opciones]

Hace un pg_dump comprimido (formato custom) de cada base en
$DIR_RESPALDOS/<base>/<base>_AAAAMMDD-HHMMSS.dump, más los usuarios y
permisos en globales/. Revisa que cada archivo no esté vacío y que pg_restore
lo pueda leer.

Conserva el más reciente de cada uno de los últimos $RESPALDOS_DIARIOS días y el más
reciente de cada una de las últimas $RESPALDOS_SEMANALES semanas.

Si RCLONE_DESTINO está puesto en /etc/autoalojado.conf y rclone está
instalado, copia la carpeta de respaldos a ese destino.

Opciones:
  --instalar-timer [HORARIO]  instalar el timer de systemd que lo corre cada
                              día (por defecto a las 03:15) y salir
  --quitar-timer              desactivar y borrar el timer
  --simular                   mostrar lo que haría sin cambiar nada
  --ayuda                     mostrar esta ayuda
EOF
}

ACCION=respaldar
HORARIO="*-*-* 03:15:00"
while (( $# )); do
  case $1 in
    --instalar-timer)
      ACCION=instalar
      if [[ -n ${2-} && ${2-} != --* ]]; then
        HORARIO=$2
        shift
      fi
      shift ;;
    --quitar-timer) ACCION=quitar; shift ;;
    --simular) SIMULAR=1; shift ;;
    --ayuda|-h) uso; exit 0 ;;
    *) uso_incorrecto "opción desconocida: $1" ;;
  esac
done

requerir_root
if (( SIMULAR )); then
  info "Modo simulación: no se cambia nada."
fi

SERVICIO="$DIR_SYSTEMD/respaldo-postgres.service"
TIMER="$DIR_SYSTEMD/respaldo-postgres.timer"

# --- Timer --------------------------------------------------------------------

if [[ $ACCION == instalar ]]; then
  if [[ $HORARIO == *$'\n'* ]]; then
    uso_incorrecto "horario no válido"
  fi
  if command -v systemd-analyze >/dev/null 2>&1 && ! systemd-analyze calendar "$HORARIO" >/dev/null 2>&1; then
    uso_incorrecto "systemd no entiende el horario \"$HORARIO\" (ejemplo: \"*-*-* 03:15:00\")"
  fi
  paso "Timer de respaldos ($HORARIO)"
  crear_dir "$DIR_SYSTEMD" 755
  CONTENIDO=$(rellenar_plantilla "$DIR_PLANTILLAS/respaldo-postgres.service" \
    SCRIPT_RESPALDO="$DIR/postgres/respaldo-postgres.sh") || exit 1
  escribir_archivo "$SERVICIO" 644 root:root <<<"$CONTENIDO"
  CONTENIDO=$(rellenar_plantilla "$DIR_PLANTILLAS/respaldo-postgres.timer" HORARIO="$HORARIO") || exit 1
  escribir_archivo "$TIMER" 644 root:root <<<"$CONTENIDO"
  ejecutar systemctl daemon-reload
  ejecutar systemctl enable --now respaldo-postgres.timer
  listo "instalado. Para respaldar ahora: sudo systemctl start respaldo-postgres.service"
  info "Para ver cómo le fue: journalctl -u respaldo-postgres.service"
  exit 0
fi

if [[ $ACCION == quitar ]]; then
  paso "Quitar el timer de respaldos"
  if [[ -f $TIMER ]]; then
    ejecutar systemctl disable --now respaldo-postgres.timer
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

# --- Respaldo -----------------------------------------------------------------

requerir_comando docker gzip

en_postgres() {
  docker exec -i "$CONTENEDOR_POSTGRES" "$@"
}

paso "Bases en $CONTENEDOR_POSTGRES"
SALUD=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$CONTENEDOR_POSTGRES" 2>/dev/null || true)
BASES=()
if [[ $SALUD == healthy ]]; then
  LISTA=$(en_postgres psql -X -U postgres -d postgres -tAc \
    "SELECT datname FROM pg_database WHERE NOT datistemplate AND datname <> 'postgres' ORDER BY datname") \
    || morir "no pude pedir la lista de bases a Postgres"
  if [[ -n $LISTA ]]; then
    mapfile -t BASES <<<"$LISTA"
  fi
elif (( SIMULAR )); then
  aviso "el contenedor $CONTENEDOR_POSTGRES no está listo; sigo la simulación sin bases"
else
  morir "el contenedor $CONTENEDOR_POSTGRES no está corriendo o no está listo (estado: ${SALUD:-no existe})"
fi
if (( ${#BASES[@]} == 0 )); then
  listo "no hay bases de apps; solo respaldo los usuarios"
else
  info "${BASES[*]}"
fi

FECHA=$(date +%Y%m%d-%H%M%S)
FALLOS=0
crear_dir "$DIR_RESPALDOS" 700 root:root

# guardar <archivo final> <comando ...>: escribe la salida del comando en un
# temporal y solo lo renombra si no quedó vacío.
guardar() {
  local final=$1 tmp
  shift
  if (( SIMULAR )); then
    simulado "$(mostrar_comando "$@") > $final"
    return 0
  fi
  tmp="$final.parcial"
  if ! "$@" > "$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  if [[ ! -s $tmp ]]; then
    rm -f "$tmp"
    error "el respaldo quedó vacío: $final"
    return 1
  fi
  mv -f "$tmp" "$final"
}

# shellcheck disable=SC2317  # se llama a través de guardar
respaldar_globales() {
  en_postgres pg_dumpall -U postgres --globals-only | gzip -c
}

paso "Respaldo"
crear_dir "$DIR_RESPALDOS/globales" 700 root:root
if guardar "$DIR_RESPALDOS/globales/globales_$FECHA.sql.gz" respaldar_globales \
  && { (( SIMULAR )) || gzip -t "$DIR_RESPALDOS/globales/globales_$FECHA.sql.gz"; }; then
  listo "usuarios y permisos"
else
  error "falló el respaldo de usuarios y permisos"
  FALLOS=$((FALLOS + 1))
fi

for base in "${BASES[@]}"; do
  if [[ ! $base =~ ^[A-Za-z0-9_-]+$ ]]; then
    error "no respaldo la base \"$base\": su nombre tiene caracteres que no uso en rutas"
    FALLOS=$((FALLOS + 1))
    continue
  fi
  crear_dir "$DIR_RESPALDOS/$base" 700 root:root
  archivo="$DIR_RESPALDOS/$base/${base}_$FECHA.dump"
  if ! guardar "$archivo" en_postgres pg_dump -U postgres -Fc -Z 6 "$base"; then
    error "falló pg_dump de $base"
    FALLOS=$((FALLOS + 1))
    continue
  fi
  if (( ! SIMULAR )); then
    if ! en_postgres pg_restore --list < "$archivo" >/dev/null 2>&1; then
      error "pg_restore no puede leer $archivo; lo borro"
      rm -f "$archivo"
      FALLOS=$((FALLOS + 1))
      continue
    fi
    listo "$base ($(du -h "$archivo" | cut -f1))"
  fi
done

# --- Rotación -----------------------------------------------------------------

paso "Rotación ($RESPALDOS_DIARIOS diarios, $RESPALDOS_SEMANALES semanales)"
BORRADOS=0
for carpeta in "$DIR_RESPALDOS"/*/; do
  [[ -d $carpeta ]] || continue
  archivos=()
  for f in "$carpeta"*.dump "$carpeta"*.sql.gz; do
    if [[ -f $f ]]; then
      archivos+=("$(basename "$f")")
    fi
  done
  (( ${#archivos[@]} )) || continue
  while IFS= read -r viejo; do
    [[ -n $viejo ]] || continue
    ejecutar rm -f "$carpeta$viejo"
    BORRADOS=$((BORRADOS + 1))
  done < <(respaldos_a_borrar "$RESPALDOS_DIARIOS" "$RESPALDOS_SEMANALES" "${archivos[@]}")
done
listo "$BORRADOS respaldo(s) viejo(s) borrado(s)"

# --- Copia fuera del servidor -------------------------------------------------

if [[ -n $RCLONE_DESTINO ]]; then
  paso "Copia con rclone a $RCLONE_DESTINO"
  if ! command -v rclone >/dev/null 2>&1; then
    error "RCLONE_DESTINO está puesto pero rclone no está instalado (sudo apt install rclone)"
    FALLOS=$((FALLOS + 1))
  elif ejecutar rclone copy --include '*.dump' --include '*.sql.gz' "$DIR_RESPALDOS" "$RCLONE_DESTINO"; then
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
