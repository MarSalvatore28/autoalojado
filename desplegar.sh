#!/usr/bin/env bash
# Despliega una rama de un repositorio como un release nuevo. Si el release no
# pasa la prueba de salud, la app vuelve sola al release anterior.
set -euo pipefail

DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/comun.sh
source "$DIR/lib/comun.sh"

uso() {
  cat <<EOF
Uso: ./desplegar.sh [opciones] <nombre> [repo-git] [rama]

Clona la rama en $RAIZ_APPS/<nombre>/releases/<fecha>, instala dependencias,
corre las migraciones si la app las tiene, apunta current al release nuevo y
recarga pm2 sin cortar el servicio. Luego prueba la ruta de salud; si no
responde, vuelve al release anterior y termina con código 3.

Si no das repo ni rama, se usan los del último despliegue. La rama por
defecto es main. Se guardan los últimos $RELEASES_A_CONSERVAR releases.

Córrelo como $USUARIO_DESPLIEGUE (si lo corres como root, cambia de usuario solo).

Opciones:
  --simular   mostrar lo que haría sin cambiar nada
  --ayuda     mostrar esta ayuda

Ejemplo:
  ./desplegar.sh teleconsulta https://github.com/MarSalvatore28/teleconsulta.git main
EOF
}

reiniciar_como_despliegue "$@"

POSICIONALES=()
while (( $# )); do
  case $1 in
    --simular) SIMULAR=1; shift ;;
    --ayuda|-h) uso; exit 0 ;;
    --*) uso_incorrecto "opción desconocida: $1" ;;
    *) POSICIONALES+=("$1"); shift ;;
  esac
done

if (( ${#POSICIONALES[@]} < 1 || ${#POSICIONALES[@]} > 3 )); then
  uso_incorrecto "se espera: <nombre> [repo-git] [rama]"
fi
NOMBRE=${POSICIONALES[0]}
validar_nombre_app "$NOMBRE" || exit 2
cargar_app "$NOMBRE"
DIR_APP=$APP_DIR
ULTIMO="$DIR_APP/ultimo-despliegue"

REPO=${POSICIONALES[1]:-$(leer_valor "$ULTIMO" REPO || true)}
RAMA=${POSICIONALES[2]:-$(leer_valor "$ULTIMO" RAMA || echo main)}
if [[ -z $REPO ]]; then
  uso_incorrecto "falta el repositorio (es el primer despliegue de $NOMBRE)"
fi
validar_repo "$REPO" || exit 2
validar_rama "$RAMA" || exit 2

if [[ -z $RAIZ && $(id -un) != "$USUARIO_DESPLIEGUE" ]]; then
  if (( SIMULAR )); then
    aviso "la ejecución real hay que hacerla como $USUARIO_DESPLIEGUE"
  else
    morir "corre desplegar.sh como $USUARIO_DESPLIEGUE (por ejemplo: sudo -u $USUARIO_DESPLIEGUE -H ./desplegar.sh ...)"
  fi
fi
requerir_comando git npm node pm2 curl
if (( SIMULAR )); then
  info "Modo simulación: no se cambia nada."
fi
tomar_candado "$DIR_APP/.candado"

RELEASE=$(date -u +%Y%m%d%H%M%S)
while [[ -e $DIR_APP/releases/$RELEASE ]]; do
  sleep 1
  RELEASE=$(date -u +%Y%m%d%H%M%S)
done
DIR_REL="$DIR_APP/releases/$RELEASE"
ANTERIOR=$(release_actual "$DIR_APP")
ACTIVADO=0

# Si algo falla antes de activar, se borra el release a medias.
# shellcheck disable=SC2317  # se llama desde trap
limpiar() {
  local codigo=$?
  if (( codigo != 0 && ! ACTIVADO && ! SIMULAR )) && [[ -d $DIR_REL ]]; then
    rm -rf "$DIR_REL"
    error "el despliegue falló antes de activar el release; borré $DIR_REL"
    anotar_historial "$DIR_APP" "falló $RELEASE ($REPO $RAMA) antes de activar"
  fi
}
trap limpiar EXIT

# en_release <comando ...>: corre un comando dentro del release con las variables de shared/.env.
en_release() {
  if (( SIMULAR )); then
    simulado "en releases/$RELEASE: $(mostrar_comando "$@")"
    return 0
  fi
  (
    cd "$DIR_REL" || exit 1
    exportar_env "$DIR_APP/shared/.env"
    export NODE_ENV=production
    "$@"
  )
}

# --- Código -------------------------------------------------------------------

paso "Release $RELEASE: $REPO ($RAMA)"
ejecutar git clone --quiet --depth 1 --single-branch --branch "$RAMA" "$REPO" "$DIR_REL"
if (( SIMULAR )); then
  REVISION="(simulado)"
else
  REVISION=$(git -C "$DIR_REL" rev-parse --short HEAD)
  rm -rf "$DIR_REL/.git"
  printf '%s\n' "$REVISION" > "$DIR_REL/REVISION"
fi
listo "commit $REVISION"

# enlazar_compartido <nombre>: cambia lo que traiga el repo por un enlace a shared/<nombre>.
enlazar_compartido() {
  local n=$1
  if (( ! SIMULAR )) && [[ -e $DIR_REL/$n && ! -L $DIR_REL/$n ]]; then
    aviso "el repo trae $n; se reemplaza por shared/$n"
    rm -rf "${DIR_REL:?}/$n"
  fi
  ejecutar ln -sfn "../../shared/$n" "$DIR_REL/$n"
}

paso "Archivos compartidos"
if [[ ! -f $DIR_APP/shared/.env ]]; then
  aviso "no existe shared/.env; la app arranca sin variables propias"
fi
enlazar_compartido .env
read -ra CARPETAS <<<"$APP_COMPARTIDOS"
for carpeta in "${CARPETAS[@]}"; do
  crear_dir "$DIR_APP/shared/$carpeta" 750
  enlazar_compartido "$carpeta"
done

paso "Dependencias"
if (( ! SIMULAR )) && [[ ! -f $DIR_REL/package-lock.json ]]; then
  morir "el repo no tiene package-lock.json y npm ci lo necesita. Corre npm install en tu máquina y súbelo."
fi
if [[ -n $APP_COMANDO_COMPILAR ]]; then
  en_release npm ci --include=dev --no-audit --no-fund
  en_release bash -c "$APP_COMANDO_COMPILAR"
  en_release npm prune --omit=dev --no-audit --no-fund
else
  en_release npm ci --omit=dev --no-audit --no-fund
fi

if [[ -n $APP_COMANDO_MIGRAR ]]; then
  paso "Migraciones"
  if ! en_release bash -c "$APP_COMANDO_MIGRAR"; then
    morir "las migraciones fallaron; el release no se activó y la app sigue igual"
  fi
fi

# --- Activación ---------------------------------------------------------------

paso "Activar $RELEASE"
cambiar_current "$DIR_APP" "$RELEASE"
ACTIVADO=1
PM2_OK=1
recargar_pm2 "$DIR_APP" || PM2_OK=0

paso "Prueba de salud"
if (( SIMULAR )); then
  simulado "pedir http://127.0.0.1:${APP_PUERTO}${APP_RUTA_SALUD} hasta $INTENTOS_SALUD veces, cada ${ESPERA_SALUD}s"
elif (( PM2_OK )) && probar_salud "$APP_PUERTO" "$APP_RUTA_SALUD" && pm2_en_linea "$NOMBRE"; then
  listo "$NOMBRE responde con el release $RELEASE"
else
  error "el release $RELEASE no pasó la prueba de salud en ${APP_RUTA_SALUD}"
  if [[ -n $ANTERIOR && -d $DIR_APP/releases/$ANTERIOR ]]; then
    paso "Volviendo a $ANTERIOR"
    cambiar_current "$DIR_APP" "$ANTERIOR"
    recargar_pm2 "$DIR_APP" || true
    if probar_salud "$APP_PUERTO" "$APP_RUTA_SALUD"; then
      listo "la app volvió a $ANTERIOR y responde"
    else
      error "con $ANTERIOR tampoco responde. Revisa: pm2 logs $NOMBRE"
    fi
    rm -rf "$DIR_REL"
    anotar_historial "$DIR_APP" "falló $RELEASE ($REPO $RAMA $REVISION); se volvió a $ANTERIOR"
  else
    error "no hay release anterior al que volver; la app queda con $RELEASE"
    info "Mira qué pasa con: pm2 logs $NOMBRE"
    anotar_historial "$DIR_APP" "falló $RELEASE ($REPO $RAMA $REVISION); no había release anterior"
  fi
  exit 3
fi

escribir_archivo "$ULTIMO" 644 <<EOF
REPO=$REPO
RAMA=$RAMA
RELEASE=$RELEASE
REVISION=$REVISION
FECHA=$(date '+%Y-%m-%d %H:%M:%S')
EOF
anotar_historial "$DIR_APP" "desplegado $RELEASE ($REPO $RAMA $REVISION)"

# --- Limpieza -----------------------------------------------------------------

paso "Limpieza de releases viejos"
mapfile -t RELEASES < <(listar_releases "$DIR_APP")
if (( SIMULAR )); then
  RELEASES+=("$RELEASE")
fi
mapfile -t SOBRAN < <(releases_a_borrar "$RELEASES_A_CONSERVAR" "$RELEASE" "${RELEASES[@]}")
if (( ${#SOBRAN[@]} == 0 )); then
  listo "no sobra ninguno"
fi
for r in "${SOBRAN[@]}"; do
  ejecutar rm -rf "$DIR_APP/releases/$r"
  info "borrado $r"
done

paso "Listo"
if (( SIMULAR )); then
  info "Fue una simulación; no se cambió nada."
else
  info "$NOMBRE corre el release $RELEASE (commit $REVISION)."
  info "Si algo anda mal: ./revertir.sh $NOMBRE"
fi
