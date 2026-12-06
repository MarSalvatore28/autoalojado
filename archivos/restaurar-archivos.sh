#!/usr/bin/env bash
# Restaura un respaldo hecho por respaldo-archivos.sh en las carpetas
# compartidas de la app.
set -euo pipefail

DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/comun.sh
source "$DIR/lib/comun.sh"

uso() {
  cat <<EOF
Uso: sudo ./archivos/restaurar-archivos.sh [opciones] <app> [archivo]

Restaura el respaldo más reciente de $DIR_RESPALDOS_ARCHIVOS/<app>/ (o el
archivo que indiques) en $RAIZ_APPS/<app>/shared/:

  1. Revisa que el archivo se pueda leer, que sea de esa app y que cada base
     SQLite pase PRAGMA integrity_check.
  2. Detiene la app en pm2.
  3. Aparta cada carpeta actual como shared/<carpeta>.antes-de-restaurar-<fecha>
     y pone en su lugar la del respaldo, con dueño $USUARIO_DESPLIEGUE.
  4. Arranca la app y prueba su ruta de salud.

Solo toca las carpetas que vienen en el respaldo (y shared/.env si se
respaldó con --con-env).

Opciones:
  --sin-copia   no guardar las carpetas que había (se borran al final)
  --si          no pedir confirmación
  --simular     mostrar lo que haría sin cambiar nada
  --ayuda       mostrar esta ayuda

Ejemplos:
  sudo ./archivos/restaurar-archivos.sh contesta
  sudo ./archivos/restaurar-archivos.sh contesta contesta_20261206-034500.tar.gz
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
  uso_incorrecto "se espera: <app> [archivo]"
fi
APP=${POSICIONALES[0]}
validar_nombre_app "$APP" || exit 2
cargar_app "$APP"

requerir_root
requerir_comando tar gzip pm2 curl
if (( SIMULAR )); then
  info "Modo simulación: no se cambia nada."
fi

U=$USUARIO_DESPLIEGUE
SHARED="$APP_DIR/shared"
ORIGEN="$DIR_RESPALDOS_ARCHIVOS/$APP"

# --- Qué respaldo -------------------------------------------------------------

if (( ${#POSICIONALES[@]} == 2 )); then
  ARCHIVO=${POSICIONALES[1]}
  # Con solo el nombre, se busca en la carpeta de respaldos de la app.
  if [[ ! -e $ARCHIVO && $ARCHIVO != */* && -e $ORIGEN/$ARCHIVO ]]; then
    ARCHIVO="$ORIGEN/$ARCHIVO"
  fi
else
  ARCHIVO=""
  for f in "$ORIGEN/${APP}"_*.tar.gz; do
    if [[ -f $f ]] && fecha_de_respaldo "$f" >/dev/null; then
      ARCHIVO=$f
    fi
  done
  if [[ -z $ARCHIVO ]]; then
    morir "no hay respaldos de $APP en $ORIGEN" 2
  fi
fi
if [[ ! -f $ARCHIVO || ! -r $ARCHIVO ]]; then
  uso_incorrecto "no puedo leer el archivo $ARCHIVO"
fi

paso "Revisiones de $(basename "$ARCHIVO")"
if ! MIEMBROS=$(tar -tzf "$ARCHIVO" 2>/dev/null); then
  morir "el archivo está dañado o no es un .tar.gz: $ARCHIVO"
fi
if ! grep -qx '\.respaldo\.conf' <<<"$MIEMBROS"; then
  morir "el archivo no es un respaldo de respaldo-archivos.sh (le falta .respaldo.conf)"
fi
MANIFIESTO=$(tar -xzOf "$ARCHIVO" .respaldo.conf)
dato() {
  leer_valor <(printf '%s\n' "$MANIFIESTO") "$1" || true
}
APP_RESPALDO=$(dato APP)
if [[ $APP_RESPALDO != "$APP" ]]; then
  morir "el respaldo es de la app \"$APP_RESPALDO\", no de $APP" 2
fi
read -ra CARPETAS <<<"$(dato CARPETAS)"
CON_ENV=$(dato ENV)
for carpeta in "${CARPETAS[@]}"; do
  if [[ ! $carpeta =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]]; then
    morir "el respaldo trae una carpeta con un nombre que no acepto: $carpeta"
  fi
done
PERMITIDOS=" .respaldo.conf ${CARPETAS[*]} "
if [[ $CON_ENV == 1 ]]; then
  PERMITIDOS+=".env "
fi
while IFS= read -r miembro; do
  [[ -n $miembro ]] || continue
  miembro=${miembro#./}
  primero=${miembro%%/*}
  if [[ $miembro == /* || /$miembro/ == */../* || $PERMITIDOS != *" $primero "* ]]; then
    morir "el respaldo trae algo fuera de las carpetas compartidas: $miembro"
  fi
done <<<"$MIEMBROS"
REEMPLAZAR=("${CARPETAS[@]}")
if [[ $CON_ENV == 1 ]]; then
  REEMPLAZAR+=(.env)
fi
if (( ${#REEMPLAZAR[@]} == 0 )); then
  morir "el respaldo no trae ninguna carpeta"
fi
listo "respaldo de $APP del $(dato FECHA): ${REEMPLAZAR[*]}"

read -ra DECLARADAS <<<"$APP_COMPARTIDOS"
for carpeta in "${CARPETAS[@]}"; do
  if [[ " ${DECLARADAS[*]} " != *" $carpeta "* ]]; then
    aviso "$carpeta no está en las carpetas compartidas de $APP; la restauro igual, pero los releases no la enlazan (nueva-app.sh --compartir)"
  fi
done

FECHA=$(date +%Y%m%d-%H%M%S)
TEMPORAL=""
# shellcheck disable=SC2317  # se llama desde trap
limpiar() {
  if [[ -n $TEMPORAL && -d $TEMPORAL ]]; then
    rm -rf "$TEMPORAL"
  fi
}
trap limpiar EXIT

# Se extrae en una carpeta junto a shared (mismo disco) para que el cambio
# final sea un mv, que no copia nada.
if (( SIMULAR )); then
  simulado "extraer $ARCHIVO en una carpeta temporal de $APP_DIR"
else
  TEMPORAL=$(mktemp -d "$APP_DIR/.restaurar-archivos.XXXXXX")
  if ! tar -xzf "$ARCHIVO" -C "$TEMPORAL" --no-same-owner; then
    morir "no pude extraer $ARCHIVO; no cambié nada"
  fi
  BASES=()
  while IFS= read -r -d '' f; do
    if [[ $(LC_ALL=C head -c 15 "$f" 2>/dev/null) == "SQLite format 3" ]]; then
      BASES+=("$f")
    fi
  done < <(find "$TEMPORAL" -type f \( -name '*.db' -o -name '*.sqlite' -o -name '*.sqlite3' \) -print0 | LC_ALL=C sort -z)
  if (( ${#BASES[@]} > 0 )); then
    requerir_comando sqlite3
  fi
  for base in "${BASES[@]}"; do
    revision=$(sqlite3 "$base" "PRAGMA integrity_check" 2>&1 || true)
    if [[ $revision != ok ]]; then
      error "${base#"$TEMPORAL"/} no pasó PRAGMA integrity_check:"
      while IFS= read -r linea; do info "$linea"; done < <(head -n 10 <<<"$revision")
      morir "el respaldo tiene una base dañada; no cambié nada"
    fi
    listo "${base#"$TEMPORAL"/}: integrity_check ok"
  done
fi

confirmar "Se van a reemplazar ${REEMPLAZAR[*]} de $APP con $(basename "$ARCHIVO") y la app se detiene mientras tanto." \
  || morir "cancelado"

tomar_candado "$APP_DIR/.candado"
if soy_root && [[ -f $APP_DIR/.candado ]]; then
  chown "$U:$U" "$APP_DIR/.candado"
fi

# --- Restauración -------------------------------------------------------------

paso "Detener $APP"
DETENIDA=0
if como_usuario "$U" pm2 stop "$APP"; then
  DETENIDA=1
else
  aviso "pm2 no pudo detener $APP (¿no está desplegada?); sigo igual"
fi

paso "Restaurar ${REEMPLAZAR[*]}"
APARTADAS=()
for nombre in "${REEMPLAZAR[@]}"; do
  actual="$SHARED/$nombre"
  apartada="$actual.antes-de-restaurar-$FECHA"
  n=1
  while [[ -e $apartada || -L $apartada ]]; do
    n=$((n + 1))
    apartada="$actual.antes-de-restaurar-$FECHA-$n"
  done
  if [[ -e $actual || -L $actual ]]; then
    if (( SIMULAR )); then
      simulado "apartar shared/$nombre como shared/$(basename "$apartada")"
    elif ! mv "$actual" "$apartada"; then
      morir "no pude apartar shared/$nombre; la app quedó detenida. Revisa y arráncala con: pm2 start $APP"
    fi
    APARTADAS+=("$apartada")
  fi
  if (( SIMULAR )); then
    simulado "poner shared/$nombre del respaldo"
  else
    if ! mv "$TEMPORAL/$nombre" "$actual"; then
      morir "no pude poner shared/$nombre del respaldo; lo que había está en ${apartada}. La app quedó detenida."
    fi
    if soy_root; then
      chown -R "$U:$U" "$actual"
    fi
    if [[ $nombre == .env ]]; then
      ajustar "$actual" 600
    else
      ajustar "$actual" 750
    fi
  fi
  listo "shared/$nombre"
done

if (( ${#APARTADAS[@]} > 0 )); then
  if (( COPIA )); then
    info "Lo que había quedó en:"
    for a in "${APARTADAS[@]}"; do
      info "  $a"
    done
  else
    for a in "${APARTADAS[@]}"; do
      ejecutar rm -rf "$a"
    done
    info "--sin-copia: borré lo que había"
  fi
fi
anotar_historial "$APP_DIR" "restaurados ${REEMPLAZAR[*]} desde $(basename "$ARCHIVO")"

# --- Arranque y salud ---------------------------------------------------------

if (( ! DETENIDA )); then
  paso "Listo"
  info "La app no estaba en pm2, así que no la arranqué. Despliégala con: ./desplegar.sh $APP"
  exit 0
fi

paso "Arrancar $APP"
if ! como_usuario "$U" pm2 restart "$APP"; then
  morir "pm2 no pudo arrancar $APP. Revisa: pm2 logs $APP"
fi

paso "Prueba de salud"
if (( SIMULAR )); then
  simulado "pedir http://127.0.0.1:${APP_PUERTO}${APP_RUTA_SALUD} hasta $INTENTOS_SALUD veces, cada ${ESPERA_SALUD}s"
  info "Fue una simulación; no se cambió nada."
  exit 0
fi
if probar_salud "$APP_PUERTO" "$APP_RUTA_SALUD"; then
  listo "$APP responde con los datos de $(basename "$ARCHIVO")"
else
  error "$APP no responde en ${APP_RUTA_SALUD} después de restaurar. Revisa: pm2 logs $APP"
  if (( COPIA && ${#APARTADAS[@]} > 0 )); then
    info "Para volver a como estaba: pm2 stop $APP, luego"
    for a in "${APARTADAS[@]}"; do
      info "  sudo rm -rf ${a%.antes-de-restaurar-*} && sudo mv $a ${a%.antes-de-restaurar-*}"
    done
    info "y pm2 start $APP"
  fi
  exit 1
fi
