#!/usr/bin/env bash
# Crea en Postgres una base y un usuario para una app, con una contraseña
# aleatoria, y deja DATABASE_URL en el shared/.env de la app.
set -euo pipefail

DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/comun.sh
source "$DIR/lib/comun.sh"

uso() {
  cat <<EOF
Uso: sudo ./postgres/crear-base.sh [opciones] <app>

Crea la base y el usuario <app> (los guiones pasan a guion bajo) en el
contenedor $CONTENEDOR_POSTGRES, y escribe en $RAIZ_APPS/<app>/shared/.env:

  DATABASE_URL=postgresql://<usuario>:<clave>@127.0.0.1:5432/<base>

Si la base y el usuario ya existen y el .env ya tiene DATABASE_URL, no cambia nada.

Opciones:
  --nueva-clave   cambiar la contraseña del usuario y actualizar el .env
  --simular       mostrar lo que haría sin cambiar nada
  --ayuda         mostrar esta ayuda

Después de crear la base o cambiar la clave, despliega de nuevo la app para
que tome el valor.
EOF
}

NUEVA_CLAVE=0
POSICIONALES=()
while (( $# )); do
  case $1 in
    --nueva-clave) NUEVA_CLAVE=1; shift ;;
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
requerir_root
requerir_comando docker openssl
if (( SIMULAR )); then
  info "Modo simulación: no se cambia nada."
fi

BASE=$(nombre_base_datos "$APP")
USUARIO=$BASE
ENV_APP="$APP_DIR/shared/.env"

psql_admin() {
  docker exec -i "$CONTENEDOR_POSTGRES" psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres "$@"
}

paso "Postgres"
SALUD=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$CONTENEDOR_POSTGRES" 2>/dev/null || true)
if [[ $SALUD != healthy ]]; then
  if (( SIMULAR )); then
    aviso "el contenedor $CONTENEDOR_POSTGRES no está listo; sigo la simulación igual"
    SALUD=simulado
  else
    error "el contenedor $CONTENEDOR_POSTGRES no está corriendo o todavía no está listo"
    info "Levántalo con: cd $DIR/postgres && sudo docker compose up -d"
    exit 1
  fi
fi

EXISTE_ROL=0
EXISTE_BASE=0
if [[ $SALUD == healthy ]]; then
  if [[ $(psql_admin -tAc "SELECT 1 FROM pg_roles WHERE rolname = '$USUARIO'") == 1 ]]; then
    EXISTE_ROL=1
  fi
  if [[ $(psql_admin -tAc "SELECT 1 FROM pg_database WHERE datname = '$BASE'") == 1 ]]; then
    EXISTE_BASE=1
  fi
fi
TIENE_URL=0
if leer_valor "$ENV_APP" DATABASE_URL >/dev/null; then
  TIENE_URL=1
fi

SQL=""
CLAVE=""
if (( EXISTE_ROL && TIENE_URL && ! NUEVA_CLAVE )); then
  listo "el usuario $USUARIO ya existe y el .env tiene DATABASE_URL; no cambio la contraseña"
elif (( EXISTE_ROL && ! NUEVA_CLAVE )); then
  error "el usuario $USUARIO ya existe en Postgres, pero $ENV_APP no tiene DATABASE_URL"
  info "Si quieres darle una contraseña nueva, repite con --nueva-clave"
  exit 1
else
  if (( ! SIMULAR )); then
    CLAVE=$(openssl rand -hex 24)
  fi
  if (( EXISTE_ROL )); then
    SQL+="ALTER ROLE $USUARIO WITH LOGIN PASSWORD '$CLAVE';"$'\n'
  else
    SQL+="CREATE ROLE $USUARIO WITH LOGIN PASSWORD '$CLAVE';"$'\n'
  fi
fi
if (( ! EXISTE_BASE )); then
  SQL+="CREATE DATABASE $BASE OWNER $USUARIO;"$'\n'
  SQL+="REVOKE ALL ON DATABASE $BASE FROM PUBLIC;"$'\n'
fi

if [[ -n $SQL ]]; then
  if (( SIMULAR )); then
    if [[ $SQL == *"CREATE ROLE"* ]]; then
      simulado "crear el usuario $USUARIO con una contraseña aleatoria"
    elif [[ $SQL == *"ALTER ROLE"* ]]; then
      simulado "cambiar la contraseña del usuario $USUARIO"
    fi
    if [[ $SQL == *"CREATE DATABASE"* ]]; then
      simulado "crear la base $BASE, de $USUARIO, sin acceso para los demás usuarios"
    fi
  else
    printf '%s' "$SQL" | psql_admin
    listo "base $BASE y usuario $USUARIO listos"
  fi
else
  listo "la base $BASE ya existe"
fi

if [[ -n $CLAVE ]] || (( SIMULAR && ! TIENE_URL )) || (( SIMULAR && NUEVA_CLAVE )); then
  paso "DATABASE_URL en $ENV_APP"
  URL="postgresql://$USUARIO:${CLAVE:-CLAVE}@127.0.0.1:5432/$BASE"
  if [[ -s $ENV_APP ]]; then
    NUEVO=$(texto_con_valor DATABASE_URL "$URL" < "$ENV_APP")
  else
    NUEVO="DATABASE_URL=$URL"
  fi
  escribir_archivo "$ENV_APP" 600 "$USUARIO_DESPLIEGUE:$USUARIO_DESPLIEGUE" <<<"$NUEVO"
  info "Despliega de nuevo $APP para que tome la conexión: ./desplegar.sh $APP"
fi
