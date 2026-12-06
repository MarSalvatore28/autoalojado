#!/usr/bin/env bash
# Da de alta una app: carpetas, .env de ejemplo, sitio de nginx con HTTPS y la
# configuración de pm2. No despliega código; eso lo hace desplegar.sh.
set -euo pipefail

DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/comun.sh
source "$DIR/lib/comun.sh"

uso() {
  cat <<EOF
Uso: sudo ./nueva-app.sh [opciones] <nombre> <dominio> <puerto>

Crea $RAIZ_APPS/<nombre>, el sitio de nginx para <dominio> con certificado de
Let's Encrypt y el ecosystem.config.cjs de pm2 para que la app escuche en <puerto>.
Se puede correr otra vez para cambiar opciones: lo que ya existe se conserva y
shared/.env nunca se sobrescribe.

Opciones:
  --script ARCHIVO     archivo de entrada de la app (por defecto index.js)
  --instancias N       procesos de pm2, un número o max (por defecto 1)
  --salud RUTA         ruta de la prueba de salud (por defecto /salud)
  --subida TAMAÑO      tamaño máximo de una subida (por defecto 10m)
  --cache TIEMPO       caché de archivos estáticos en el navegador (por defecto 7d)
  --memoria TAMAÑO     pm2 reinicia la app si pasa de esto (por defecto 400M)
  --compartir "a b"    carpetas que se conservan entre releases (shared/a, shared/b)
  --migrar "COMANDO"   comando de migraciones antes de activar cada release
  --compilar "COMANDO" comando de compilación (por ejemplo "npm run build")
  --correo CORREO      correo para Let's Encrypt
  --simular            mostrar lo que haría sin cambiar nada
  --ayuda              mostrar esta ayuda

Ejemplo:
  sudo ./nueva-app.sh teleconsulta app.ejemplo.com 3001
EOF
}

declare -A OPC=()
POSICIONALES=()

while (( $# )); do
  case $1 in
    --script|--instancias|--salud|--subida|--cache|--memoria|--correo)
      requerir_valor "$1" "${2-}"; OPC[${1#--}]=$2; shift 2 ;;
    --compartir|--migrar|--compilar)
      # Estos aceptan "" para quitar lo que había.
      if (( $# < 2 )); then uso_incorrecto "falta el valor de $1"; fi
      OPC[${1#--}]=$2; shift 2 ;;
    --simular) SIMULAR=1; shift ;;
    --ayuda|-h) uso; exit 0 ;;
    --*) uso_incorrecto "opción desconocida: $1" ;;
    *) POSICIONALES+=("$1"); shift ;;
  esac
done

if (( ${#POSICIONALES[@]} != 3 )); then
  uso_incorrecto "se esperan tres datos: <nombre> <dominio> <puerto>"
fi
NOMBRE=${POSICIONALES[0]}
DOMINIO=${POSICIONALES[1],,}
PUERTO=${POSICIONALES[2]}
validar_nombre_app "$NOMBRE" || exit 2
validar_dominio "$DOMINIO" || exit 2
validar_puerto "$PUERTO" || exit 2

# Lo que no venga como opción se toma del app.conf anterior o del valor por defecto.
opcion() {
  local clave=$1 campo=$2 defecto=$3
  if [[ -n ${OPC[$clave]+x} ]]; then
    printf '%s\n' "${OPC[$clave]}"
  else
    valor_app "$NOMBRE" "$campo" "$defecto"
  fi
}
SCRIPT=$(opcion script SCRIPT index.js)
INSTANCIAS=$(opcion instancias INSTANCIAS 1)
RUTA_SALUD=$(opcion salud RUTA_SALUD /salud)
TAMANO_SUBIDA=$(opcion subida TAMANO_SUBIDA 10m)
CACHE_ESTATICOS=$(opcion cache CACHE_ESTATICOS 7d)
MEMORIA_MAXIMA=$(opcion memoria MEMORIA_MAXIMA 400M)
COMPARTIDOS=$(opcion compartir COMPARTIDOS "")
read -ra CARPETAS <<<"$COMPARTIDOS"
COMPARTIDOS=${CARPETAS[*]}
COMANDO_MIGRAR=$(opcion migrar COMANDO_MIGRAR "")
COMANDO_COMPILAR=$(opcion compilar COMANDO_COMPILAR "")
CORREO=${OPC[correo]:-$CORREO_CERTBOT}

validar_script "$SCRIPT" || exit 2
validar_instancias "$INSTANCIAS" || exit 2
validar_ruta_salud "$RUTA_SALUD" || exit 2
validar_tamano "$TAMANO_SUBIDA" || exit 2
if [[ ! $CACHE_ESTATICOS =~ ^([1-9][0-9]*[smhdwMy]|off|max)$ ]]; then
  uso_incorrecto "caché no válida: $CACHE_ESTATICOS (usa algo como 7d, 12h, off)"
fi
if [[ ! $MEMORIA_MAXIMA =~ ^[1-9][0-9]*[KMG]$ ]]; then
  uso_incorrecto "memoria no válida: $MEMORIA_MAXIMA (usa algo como 400M o 1G)"
fi
for carpeta in "${CARPETAS[@]}"; do
  if [[ ! $carpeta =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ || $carpeta == node_modules || $carpeta == .env ]]; then
    uso_incorrecto "carpeta compartida no válida: $carpeta"
  fi
done
validar_comando "$COMANDO_MIGRAR" || exit 2
validar_comando "$COMANDO_COMPILAR" || exit 2

requerir_root
if (( SIMULAR )); then
  info "Modo simulación: no se cambia nada."
fi

U=$USUARIO_DESPLIEGUE
DIR_APP="$RAIZ_APPS/$NOMBRE"
SITIO="$DIR_NGINX/sites-available/$NOMBRE.conf"
HABILITADO="$DIR_NGINX/sites-enabled/$NOMBRE.conf"
CERTIFICADO="$DIR_LETSENCRYPT/live/$DOMINIO/fullchain.pem"

# --- Revisiones ---------------------------------------------------------------

paso "Revisiones"
if otra=$(buscar_app_por_valor "$RAIZ_APPS" PUERTO "$PUERTO" "$NOMBRE"); then
  morir "el puerto $PUERTO ya es de la app $otra" 2
fi
if otra=$(buscar_app_por_valor "$RAIZ_APPS" DOMINIO "$DOMINIO" "$NOMBRE"); then
  morir "el dominio $DOMINIO ya es de la app $otra" 2
fi
PUERTO_ANTERIOR=$(valor_app "$NOMBRE" PUERTO "")
if [[ $PUERTO != "$PUERTO_ANTERIOR" ]] && command -v ss >/dev/null 2>&1; then
  if [[ -n $(ss -Hltn "( sport = :$PUERTO )" 2>/dev/null) ]]; then
    morir "ya hay un programa escuchando en el puerto $PUERTO (míralo con: sudo ss -ltnp)" 2
  fi
fi
listo "el puerto $PUERTO y el dominio $DOMINIO están libres"
requerir_comando nginx certbot

# --- Carpetas y archivos de la app --------------------------------------------

paso "Carpetas en $DIR_APP"
crear_dir "$RAIZ_APPS" 755
for d in "$DIR_APP" "$DIR_APP/releases" "$DIR_APP/shared" "$DIR_APP/logs"; do
  crear_dir "$d" 750 "$U:$U"
done
for carpeta in "${CARPETAS[@]}"; do
  crear_dir "$DIR_APP/shared/$carpeta" 750 "$U:$U"
done

if [[ -f $DIR_APP/shared/.env ]]; then
  ajustar "$DIR_APP/shared/.env" 600 "$U:$U"
  listo "shared/.env ya existe; no lo toco"
else
  ENV=$(rellenar_plantilla "$DIR_PLANTILLAS/env.ejemplo" \
    NOMBRE="$NOMBRE" DIR_APP="${DIR_APP#"$RAIZ"}" PUERTO="$PUERTO") || exit 1
  escribir_archivo "$DIR_APP/shared/.env" 600 "$U:$U" <<<"$ENV"
fi

escribir_archivo "$DIR_APP/app.conf" 644 "$U:$U" <<EOF
# App $NOMBRE. Lo escribe nueva-app.sh; para cambiar algo, vuelve a correrlo
# con las opciones nuevas (así también se actualizan nginx y pm2).
NOMBRE=$NOMBRE
DOMINIO=$DOMINIO
PUERTO=$PUERTO
SCRIPT=$SCRIPT
INSTANCIAS=$INSTANCIAS
RUTA_SALUD=$RUTA_SALUD
TAMANO_SUBIDA=$TAMANO_SUBIDA
CACHE_ESTATICOS=$CACHE_ESTATICOS
MEMORIA_MAXIMA=$MEMORIA_MAXIMA
COMPARTIDOS="$COMPARTIDOS"
COMANDO_MIGRAR="$COMANDO_MIGRAR"
COMANDO_COMPILAR="$COMANDO_COMPILAR"
EOF

if [[ $INSTANCIAS == max ]]; then
  INSTANCIAS_JS="'max'"
else
  INSTANCIAS_JS=$INSTANCIAS
fi
ECOSYSTEM=$(rellenar_plantilla "$DIR_PLANTILLAS/ecosystem.config.cjs" \
  NOMBRE="$NOMBRE" DIR_APP="${DIR_APP#"$RAIZ"}" SCRIPT="$SCRIPT" INSTANCIAS="$INSTANCIAS_JS" \
  PUERTO="$PUERTO" MEMORIA_MAXIMA="$MEMORIA_MAXIMA") || exit 1
escribir_archivo "$DIR_APP/ecosystem.config.cjs" 644 "$U:$U" <<<"$ECOSYSTEM"

# --- nginx y certificado ------------------------------------------------------

recargar_nginx() {
  ejecutar nginx -t
  ejecutar systemctl reload nginx
}

paso "nginx"
crear_dir "$DIR_NGINX/sites-available" 755
crear_dir "$DIR_NGINX/sites-enabled" 755
crear_dir "$DIR_NGINX/conf.d" 755
crear_dir "$DIR_ACME" 755
escribir_archivo "$DIR_NGINX/conf.d/autoalojado.conf" 644 root:root < "$DIR_PLANTILLAS/nginx-comun.conf"

SITIO_ANTERIOR=""
if [[ -f $SITIO ]]; then
  SITIO_ANTERIOR=$(cat "$SITIO")
fi

if [[ -f $CERTIFICADO ]]; then
  listo "ya hay certificado para $DOMINIO"
else
  # Sin certificado nginx no acepta el bloque 443; primero un sitio solo HTTP
  # para que certbot pueda comprobar el dominio.
  ACME=$(rellenar_plantilla "$DIR_PLANTILLAS/nginx-acme.conf" DOMINIO="$DOMINIO") || exit 1
  escribir_archivo "$SITIO" 644 root:root <<<"$ACME"
  enlazar "$SITIO" "$HABILITADO"
  recargar_nginx

  paso "Certificado de Let's Encrypt para $DOMINIO"
  if [[ -n $CORREO ]]; then
    CORREO_ARGS=(--email "$CORREO")
  else
    CORREO_ARGS=(--register-unsafely-without-email)
  fi
  if ! ejecutar certbot certonly --webroot -w "${DIR_ACME#"$RAIZ"}" -d "$DOMINIO" \
    --non-interactive --agree-tos "${CORREO_ARGS[@]}" \
    --deploy-hook "systemctl reload nginx"; then
    error "certbot no pudo obtener el certificado."
    info "Revisa que el registro A (y AAAA si tienes IPv6) de $DOMINIO apunte a este"
    info "servidor y que el puerto 80 esté abierto. Luego corre otra vez este script."
    exit 1
  fi
fi

SITIO_NUEVO=$(rellenar_plantilla "$DIR_PLANTILLAS/nginx-app.conf" \
  NOMBRE="$NOMBRE" DOMINIO="$DOMINIO" PUERTO="$PUERTO" \
  TAMANO_SUBIDA="$TAMANO_SUBIDA" CACHE_ESTATICOS="$CACHE_ESTATICOS") || exit 1
escribir_archivo "$SITIO" 644 root:root <<<"$SITIO_NUEVO"
enlazar "$SITIO" "$HABILITADO"
if ! ejecutar nginx -t; then
  if [[ -n $SITIO_ANTERIOR ]]; then
    printf '%s\n' "$SITIO_ANTERIOR" > "$SITIO"
    error "nginx rechazó el sitio nuevo; dejé el anterior en $SITIO"
  else
    rm -f "$HABILITADO"
    error "nginx rechazó el sitio nuevo; lo deshabilité. Está en $SITIO"
  fi
  exit 1
fi
ejecutar systemctl reload nginx

paso "Listo"
if (( SIMULAR )); then
  info "Fue una simulación; no se cambió nada."
  exit 0
fi
if [[ -n $PUERTO_ANTERIOR && $PUERTO_ANTERIOR != "$PUERTO" ]]; then
  aviso "el puerto cambió de $PUERTO_ANTERIOR a $PUERTO; despliega de nuevo para que la app lo tome"
fi
info "La app $NOMBRE responderá en https://$DOMINIO cuando la despliegues."
info "Siguientes pasos:"
info "  1. Completa las variables:  sudo -u $U nano $DIR_APP/shared/.env"
info "  2. Si usa Postgres:         sudo ./postgres/crear-base.sh $NOMBRE"
info "  3. Despliega:               ./desplegar.sh $NOMBRE <repo-git> [rama]"
