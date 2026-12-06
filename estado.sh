#!/usr/bin/env bash
# Resumen del servidor: apps en pm2 y su salud, certificados, disco, último
# respaldo, nginx y Postgres. Solo lee; no cambia nada.
# Termina con 0 si todo está bien y con 1 si encontró algún problema.
set -euo pipefail

DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/comun.sh
source "$DIR/lib/comun.sh"

uso() {
  cat <<EOF
Uso: sudo ./estado.sh

Muestra de un vistazo cómo está el servidor. Con sudo puede revisar también los
certificados, los respaldos y la configuración de nginx.

Opciones:
  --simular   no hace diferencia: este script no cambia nada
  --ayuda     mostrar esta ayuda
EOF
}

while (( $# )); do
  case $1 in
    --simular) SIMULAR=1; shift ;;
    --ayuda|-h) uso; exit 0 ;;
    *) uso_incorrecto "opción desconocida: $1" ;;
  esac
done

PROBLEMAS=0
bien()    { printf '    %sbien%s      %s\n' "$C_VERDE" "$C_FIN" "$*"; }
atencion(){ printf '    %satención%s  %s\n' "$C_AMARILLO" "$C_FIN" "$*"; }
mal()     { printf '    %smal%s       %s\n' "$C_ROJO" "$C_FIN" "$*"; PROBLEMAS=$((PROBLEMAS + 1)); }
nota()    { printf '              %s\n' "$*"; }

U=$USUARIO_DESPLIEGUE
APPS=()
for conf in "$RAIZ_APPS"/*/app.conf; do
  if [[ -f $conf ]]; then
    APPS+=("$(basename "$(dirname "$conf")")")
  fi
done

# --- Apps ---------------------------------------------------------------------

paso "Apps"
PM2=""
if command -v pm2 >/dev/null 2>&1 && command -v node >/dev/null 2>&1; then
  if [[ $(id -un) == "$U" ]] || ! soy_root; then
    PM2=$(pm2 jlist 2>/dev/null | pm2_resumen 2>/dev/null || true)
  else
    PM2=$(sudo -u "$U" -H pm2 jlist 2>/dev/null | pm2_resumen 2>/dev/null || true)
  fi
fi

if (( ${#APPS[@]} == 0 )); then
  nota "no hay apps todavía (créalas con nueva-app.sh)"
fi
for app in "${APPS[@]}"; do
  puerto=$(valor_app "$app" PUERTO "?")
  dominio=$(valor_app "$app" DOMINIO "?")
  ruta=$(valor_app "$app" RUTA_SALUD /salud)
  release=$(release_actual "$RAIZ_APPS/$app")
  revision=""
  if [[ -n $release ]]; then
    revision=$(cat "$RAIZ_APPS/$app/releases/$release/REVISION" 2>/dev/null || true)
  fi
  estados=$(awk -F'\t' -v a="$app" '$1 == a { print $2 }' <<<"$PM2" | sort | uniq -c | awk '{ printf "%s%s x%s", (NR > 1 ? ", " : ""), $2, $1 }')
  reinicios=$(awk -F'\t' -v a="$app" '$1 == a { s += $3 } END { print s + 0 }' <<<"$PM2")
  memoria=$(awk -F'\t' -v a="$app" '$1 == a { s += $4 } END { print s + 0 }' <<<"$PM2")
  detalle="$dominio, puerto $puerto, release ${release:-ninguno}${revision:+ ($revision)}"

  if [[ -z $release ]]; then
    atencion "$app: sin desplegar ($dominio, puerto $puerto)"
    continue
  fi
  if curl -fsS -o /dev/null --max-time 5 "http://127.0.0.1:${puerto}${ruta}" 2>/dev/null; then
    salud="salud ok"
  else
    salud="no responde en $ruta"
  fi
  if [[ $salud == "salud ok" && $estados == online* && $estados != *,* ]]; then
    bien "$app: $estados, $salud"
  else
    mal "$app: pm2 ${estados:-sin proceso}, $salud"
  fi
  nota "$detalle; $reinicios reinicios, ${memoria} MB"
done

# --- Certificados -------------------------------------------------------------

paso "Certificados"
for app in "${APPS[@]}"; do
  dominio=$(valor_app "$app" DOMINIO "")
  [[ -n $dominio ]] || continue
  cert="$DIR_LETSENCRYPT/live/$dominio/fullchain.pem"
  if [[ ! -e $cert ]]; then
    if [[ -d $DIR_LETSENCRYPT/live && ! -r $DIR_LETSENCRYPT/live ]]; then
      atencion "$dominio: sin permiso para leer el certificado (corre con sudo)"
    else
      mal "$dominio: no hay certificado"
    fi
    continue
  fi
  if ! fin=$(openssl x509 -enddate -noout -in "$cert" 2>/dev/null); then
    atencion "$dominio: no pude leer el certificado"
    continue
  fi
  fin=${fin#notAfter=}
  dias=$(( ($(date -d "$fin" +%s) - $(date +%s)) / 86400 ))
  if (( dias < 10 )); then
    mal "$dominio: vence en $dias días (certbot debió renovarlo; revisa: sudo certbot renew --dry-run)"
  elif (( dias < 25 )); then
    atencion "$dominio: vence en $dias días"
  else
    bien "$dominio: vence en $dias días"
  fi
done
if (( ${#APPS[@]} == 0 )); then
  nota "sin apps, sin certificados que revisar"
fi

# --- Disco --------------------------------------------------------------------

paso "Disco"
RUTAS=("$RAIZ/")
for r in "$RAIZ_APPS" "$RAIZ/var/lib/docker" "$DIR_RESPALDOS"; do
  if [[ -d $r ]]; then
    RUTAS+=("$r")
  fi
done
while read -r _ _ usado libre uso_pct montaje; do
  pct=${uso_pct%\%}
  texto="$montaje: ${pct}% usado, $((libre / 1024 / 1024)) GB libres de $(( (usado + libre) / 1024 / 1024 )) GB"
  if (( pct >= 90 )); then
    mal "$texto"
  elif (( pct >= 80 )); then
    atencion "$texto"
  else
    bien "$texto"
  fi
done < <(df -P -k "${RUTAS[@]}" 2>/dev/null | tail -n +2 | sort -u -k6,6)

# --- Respaldos ----------------------------------------------------------------

paso "Respaldos"
if [[ ! -d $DIR_RESPALDOS ]]; then
  atencion "no existe $DIR_RESPALDOS (¿ya corriste postgres/respaldo-postgres.sh?)"
elif [[ ! -r $DIR_RESPALDOS || ! -x $DIR_RESPALDOS ]]; then
  atencion "sin permiso para leer $DIR_RESPALDOS (corre con sudo)"
else
  ultimo=$(find "$DIR_RESPALDOS" -type f \( -name '*.dump' -o -name '*.sql.gz' \) -printf '%T@ %p\n' 2>/dev/null \
    | sort -n | tail -n 1)
  if [[ -z $ultimo ]]; then
    mal "no hay ningún respaldo en $DIR_RESPALDOS"
  else
    horas=$(( ($(date +%s) - ${ultimo%%.*}) / 3600 ))
    archivo=${ultimo#* }
    if (( horas > 26 )); then
      mal "el último respaldo tiene $horas horas: ${archivo#"$DIR_RESPALDOS"/}"
    else
      bien "último respaldo hace $horas h: ${archivo#"$DIR_RESPALDOS"/}"
    fi
  fi
fi
if command -v systemctl >/dev/null 2>&1; then
  if systemctl is-active --quiet respaldo-postgres.timer 2>/dev/null; then
    proxima=$(systemctl show respaldo-postgres.timer -p NextElapseUSecRealtime --value 2>/dev/null || true)
    bien "timer de respaldos activo${proxima:+; el próximo: $proxima}"
  else
    atencion "el timer de respaldos no está activo (instálalo con: sudo ./postgres/respaldo-postgres.sh --instalar-timer)"
  fi
fi

# --- nginx y Postgres ---------------------------------------------------------

paso "nginx"
if ! command -v nginx >/dev/null 2>&1; then
  mal "nginx no está instalado"
elif ! soy_root; then
  atencion "corre con sudo para revisar la configuración"
elif salida=$(nginx -t 2>&1); then
  if systemctl is-active --quiet nginx 2>/dev/null; then
    bien "configuración válida y servicio activo"
  else
    mal "la configuración es válida pero nginx no está corriendo"
  fi
else
  mal "nginx -t encontró errores:"
  while IFS= read -r linea; do nota "$linea"; done <<<"$salida"
fi

paso "Postgres"
if ! command -v docker >/dev/null 2>&1; then
  nota "Docker no está instalado"
elif ! salud=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$CONTENEDOR_POSTGRES" 2>/dev/null); then
  if soy_root; then
    nota "no hay contenedor $CONTENEDOR_POSTGRES (no usas Postgres o no lo has levantado)"
  else
    atencion "no pude consultar Docker (corre con sudo)"
  fi
elif [[ $salud == healthy ]]; then
  bien "$CONTENEDOR_POSTGRES: healthy"
else
  mal "$CONTENEDOR_POSTGRES: $salud"
fi

echo
if (( PROBLEMAS > 0 )); then
  printf '%s%d problema(s) encontrado(s).%s\n' "$C_ROJO" "$PROBLEMAS" "$C_FIN"
  exit 1
fi
printf '%sTodo en orden.%s\n' "$C_VERDE" "$C_FIN"
