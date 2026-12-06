#!/usr/bin/env bash
# Vuelve a mano al release anterior de una app (o a uno que elijas).
set -euo pipefail

DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/comun.sh
source "$DIR/lib/comun.sh"

uso() {
  cat <<EOF
Uso: ./revertir.sh [opciones] <nombre> [release]

Apunta current al release anterior al actual (o al release que indiques),
recarga pm2 sin cortar el servicio y prueba la ruta de salud. No borra ningún
release: si te arrepientes, vuelve a correrlo con el release que quieras.

Córrelo como $USUARIO_DESPLIEGUE (si lo corres como root, cambia de usuario solo).

Opciones:
  --lista     mostrar los releases que hay y cuál está activo
  --simular   mostrar lo que haría sin cambiar nada
  --ayuda     mostrar esta ayuda
EOF
}

reiniciar_como_despliegue "$@"

LISTAR=0
POSICIONALES=()
while (( $# )); do
  case $1 in
    --lista) LISTAR=1; shift ;;
    --simular) SIMULAR=1; shift ;;
    --ayuda|-h) uso; exit 0 ;;
    --*) uso_incorrecto "opción desconocida: $1" ;;
    *) POSICIONALES+=("$1"); shift ;;
  esac
done

if (( ${#POSICIONALES[@]} < 1 || ${#POSICIONALES[@]} > 2 )); then
  uso_incorrecto "se espera: <nombre> [release]"
fi
NOMBRE=${POSICIONALES[0]}
validar_nombre_app "$NOMBRE" || exit 2
cargar_app "$NOMBRE"
DIR_APP=$APP_DIR

ACTUAL=$(release_actual "$DIR_APP")
mapfile -t RELEASES < <(listar_releases "$DIR_APP")

if (( LISTAR )); then
  for r in "${RELEASES[@]}"; do
    revision=$(cat "$DIR_APP/releases/$r/REVISION" 2>/dev/null || echo "?")
    if [[ $r == "$ACTUAL" ]]; then
      printf '  * %s  %s  (activo)\n' "$r" "$revision"
    else
      printf '    %s  %s\n' "$r" "$revision"
    fi
  done
  exit 0
fi

if [[ -z $ACTUAL ]]; then
  morir "$NOMBRE no tiene ningún release activo; despliega primero"
fi

if (( ${#POSICIONALES[@]} == 2 )); then
  DESTINO=${POSICIONALES[1]}
  if ! es_release "$DESTINO" || [[ ! -d $DIR_APP/releases/$DESTINO ]]; then
    morir "no existe el release $DESTINO. Míralos con: ./revertir.sh --lista $NOMBRE" 2
  fi
  if [[ $DESTINO == "$ACTUAL" ]]; then
    listo "$DESTINO ya es el release activo"
    exit 0
  fi
elif ! DESTINO=$(release_anterior "$ACTUAL" "${RELEASES[@]}"); then
  morir "no hay un release anterior a $ACTUAL"
fi

if [[ -z $RAIZ && $(id -un) != "$USUARIO_DESPLIEGUE" ]] && (( ! SIMULAR )); then
  morir "corre revertir.sh como $USUARIO_DESPLIEGUE"
fi
requerir_comando pm2 curl node
tomar_candado "$DIR_APP/.candado"

paso "Volviendo de $ACTUAL a $DESTINO"
cambiar_current "$DIR_APP" "$DESTINO"
recargar_pm2 "$DIR_APP"

paso "Prueba de salud"
if (( SIMULAR )); then
  simulado "pedir http://127.0.0.1:${APP_PUERTO}${APP_RUTA_SALUD}"
  info "Fue una simulación; no se cambió nada."
  exit 0
fi
anotar_historial "$DIR_APP" "revertido de $ACTUAL a $DESTINO"
if probar_salud "$APP_PUERTO" "$APP_RUTA_SALUD" && pm2_en_linea "$NOMBRE"; then
  listo "$NOMBRE corre el release $DESTINO"
else
  error "con $DESTINO la app no responde en ${APP_RUTA_SALUD}. Revisa: pm2 logs $NOMBRE"
  info "Para volver a donde estabas: ./revertir.sh $NOMBRE $ACTUAL"
  exit 1
fi
