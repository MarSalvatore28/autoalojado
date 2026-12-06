#!/usr/bin/env bash
# Restaura un respaldo hecho por respaldo-postgres.sh.
set -euo pipefail

DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/comun.sh
source "$DIR/lib/comun.sh"

uso() {
  cat <<EOF
Uso: sudo ./postgres/restaurar-postgres.sh [opciones] <archivo> [base]

Con un archivo .dump, reemplaza el contenido de la base con el del respaldo.
La base se deduce del nombre del archivo (<base>_AAAAMMDD-HHMMSS.dump) o se
indica como segundo dato. La base y su usuario tienen que existir (en un
servidor nuevo, créalos antes con crear-base.sh).

Antes de restaurar guarda una copia de cómo está la base ahora en
$DIR_RESPALDOS/antes-de-restaurar/.

Con un archivo globales_*.sql.gz, vuelve a crear los usuarios y permisos. Los
avisos de «ya existe» son normales.

Conviene detener la app mientras tanto: pm2 stop <app> (como $USUARIO_DESPLIEGUE).

Opciones:
  --sin-copia   no guardar la copia previa
  --si          no pedir confirmación
  --simular     mostrar lo que haría sin cambiar nada
  --ayuda       mostrar esta ayuda
EOF
}

COPIA=1
POSICIONALES=()
while (( $# )); do
  case $1 in
    --sin-copia) COPIA=0; shift ;;
    --si) ASUMIR_SI=1; shift ;;
    --simular) SIMULAR=1; shift ;;
    --ayuda|-h) uso; exit 0 ;;
    --*) uso_incorrecto "opción desconocida: $1" ;;
    *) POSICIONALES+=("$1"); shift ;;
  esac
done
if (( ${#POSICIONALES[@]} < 1 || ${#POSICIONALES[@]} > 2 )); then
  uso_incorrecto "se espera: <archivo> [base]"
fi
ARCHIVO=${POSICIONALES[0]}
if [[ ! -f $ARCHIVO || ! -r $ARCHIVO ]]; then
  uso_incorrecto "no puedo leer el archivo $ARCHIVO"
fi
if [[ ! -s $ARCHIVO ]]; then
  morir "el archivo está vacío: $ARCHIVO" 2
fi

case $ARCHIVO in
  *.dump) TIPO=base ;;
  *.sql.gz) TIPO=globales ;;
  *) uso_incorrecto "no reconozco el archivo; se espera .dump o .sql.gz" ;;
esac

BASE=""
if [[ $TIPO == base ]]; then
  if (( ${#POSICIONALES[@]} == 2 )); then
    BASE=${POSICIONALES[1]}
  elif ! BASE=$(base_desde_respaldo "$ARCHIVO"); then
    uso_incorrecto "no puedo deducir la base del nombre del archivo; indícala como segundo dato"
  fi
  if [[ ! $BASE =~ ^[A-Za-z0-9_-]+$ ]]; then
    uso_incorrecto "nombre de base no válido: $BASE"
  fi
fi

requerir_root
requerir_comando docker gzip
if (( SIMULAR )); then
  info "Modo simulación: no se cambia nada."
fi

en_postgres() {
  docker exec -i "$CONTENEDOR_POSTGRES" "$@"
}

SALUD=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$CONTENEDOR_POSTGRES" 2>/dev/null || true)
if [[ $SALUD != healthy ]]; then
  if (( SIMULAR )); then
    aviso "el contenedor $CONTENEDOR_POSTGRES no está listo; sigo la simulación igual"
  else
    morir "el contenedor $CONTENEDOR_POSTGRES no está corriendo o no está listo"
  fi
fi

if [[ $TIPO == globales ]]; then
  paso "Usuarios y permisos desde $(basename "$ARCHIVO")"
  if (( ! SIMULAR )) && ! gzip -t "$ARCHIVO"; then
    morir "el archivo está dañado: $ARCHIVO"
  fi
  confirmar "Se van a crear o actualizar los usuarios de Postgres con este respaldo." \
    || morir "cancelado"
  if (( SIMULAR )); then
    simulado "gunzip -c $ARCHIVO | psql -U postgres"
  else
    gzip -dc "$ARCHIVO" | en_postgres psql -X -q -U postgres -d postgres
  fi
  listo "usuarios y permisos restaurados"
  exit 0
fi

paso "Revisiones"
if [[ $SALUD == healthy ]]; then
  if [[ $(en_postgres psql -X -U postgres -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname = '$BASE'") != 1 ]]; then
    morir "no existe la base $BASE. Créala primero (crear-base.sh <app>) y vuelve a intentar"
  fi
  if ! en_postgres pg_restore --list < "$ARCHIVO" >/dev/null 2>&1; then
    morir "pg_restore no puede leer $ARCHIVO; no parece un respaldo válido"
  fi
  listo "la base $BASE existe y el respaldo se puede leer"
fi

confirmar "Se va a reemplazar TODO el contenido de la base $BASE con $(basename "$ARCHIVO")." \
  || morir "cancelado"

if (( COPIA )); then
  paso "Copia previa de $BASE"
  DESTINO="$DIR_RESPALDOS/antes-de-restaurar"
  crear_dir "$DIR_RESPALDOS" 700 root:root
  crear_dir "$DESTINO" 700 root:root
  COPIA_PREVIA="$DESTINO/${BASE}_$(date +%Y%m%d-%H%M%S).dump"
  if (( SIMULAR )); then
    simulado "pg_dump de $BASE en $COPIA_PREVIA"
  else
    if ! en_postgres pg_dump -U postgres -Fc "$BASE" > "$COPIA_PREVIA" || [[ ! -s $COPIA_PREVIA ]]; then
      rm -f "$COPIA_PREVIA"
      morir "no pude sacar la copia previa; no restauro nada"
    fi
    listo "$COPIA_PREVIA"
  fi
fi

paso "Restaurando $BASE"
if (( SIMULAR )); then
  simulado "pg_restore --clean --if-exists --single-transaction -d $BASE < $ARCHIVO"
  info "Fue una simulación; no se cambió nada."
  exit 0
fi
if ! en_postgres pg_restore -U postgres -d "$BASE" --clean --if-exists --single-transaction < "$ARCHIVO"; then
  morir "pg_restore falló; como corre en una sola transacción, la base quedó como estaba"
fi
listo "base $BASE restaurada desde $(basename "$ARCHIVO")"
info "Si detuviste la app, arráncala otra vez: pm2 start <app> (como $USUARIO_DESPLIEGUE)"
