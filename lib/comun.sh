#!/usr/bin/env bash
# shellcheck disable=SC2034  # las variables las usan los scripts que cargan este archivo
# Funciones comunes de autoalojado. Los scripts la cargan con source y ya traen
# set -euo pipefail, por eso aquí no se repite.
#
# Códigos de salida de todos los scripts:
#   0  terminó bien
#   1  falló algo durante la ejecución
#   2  uso incorrecto: faltan argumentos o algún valor no es válido
#   3  (desplegar.sh) el release nuevo no pasó la prueba de salud y se volvió al anterior

DIR_AUTOALOJADO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
DIR_PLANTILLAS="$DIR_AUTOALOJADO/plantillas"

# shellcheck source=lib/config.sh
source "$DIR_AUTOALOJADO/lib/config.sh"
# shellcheck source=lib/plantillas.sh
source "$DIR_AUTOALOJADO/lib/plantillas.sh"
# shellcheck source=lib/validar.sh
source "$DIR_AUTOALOJADO/lib/validar.sh"
# shellcheck source=lib/rotacion.sh
source "$DIR_AUTOALOJADO/lib/rotacion.sh"

# AUTOALOJADO_RAIZ antepone una carpeta a todas las rutas del sistema (/etc, /srv,
# /var). Sirve para las pruebas; en un servidor real se deja vacía.
RAIZ="${AUTOALOJADO_RAIZ:-}"
ARCHIVO_CONFIG="$RAIZ/etc/autoalojado.conf"

# Claves que se pueden poner en /etc/autoalojado.conf. Una variable de entorno con
# el mismo nombre tiene prioridad sobre el archivo.
CLAVES_CONFIG=(
  USUARIO_DESPLIEGUE RAIZ_APPS DIR_RESPALDOS CONTENEDOR_POSTGRES CORREO_CERTBOT
  RCLONE_DESTINO RESPALDOS_DIARIOS RESPALDOS_SEMANALES RELEASES_A_CONSERVAR
  INTENTOS_SALUD ESPERA_SALUD DIR_RESPALDOS_ARCHIVOS RESPALDOS_ARCHIVOS_DIARIOS
  RESPALDOS_ARCHIVOS_SEMANALES
)

cargar_config() {
  local clave valor
  for clave in "${CLAVES_CONFIG[@]}"; do
    if [[ -n ${!clave+x} ]]; then
      continue
    fi
    if valor=$(leer_valor "$ARCHIVO_CONFIG" "$clave"); then
      printf -v "$clave" '%s' "$valor"
    fi
  done
}
cargar_config

: "${USUARIO_DESPLIEGUE:=despliegue}"
: "${CONTENEDOR_POSTGRES:=autoalojado-postgres}"
: "${CORREO_CERTBOT:=}"
: "${RCLONE_DESTINO:=}"
: "${RESPALDOS_DIARIOS:=7}"
: "${RESPALDOS_SEMANALES:=4}"
: "${RESPALDOS_ARCHIVOS_DIARIOS:=14}"
: "${RESPALDOS_ARCHIVOS_SEMANALES:=4}"
: "${RELEASES_A_CONSERVAR:=5}"
: "${INTENTOS_SALUD:=10}"
: "${ESPERA_SALUD:=3}"
RAIZ_APPS="$RAIZ${RAIZ_APPS:-/srv/apps}"
DIR_RESPALDOS="$RAIZ${DIR_RESPALDOS:-/var/backups/postgres}"
DIR_RESPALDOS_ARCHIVOS="$RAIZ${DIR_RESPALDOS_ARCHIVOS:-/var/backups/archivos}"
DIR_NGINX="$RAIZ/etc/nginx"
DIR_LETSENCRYPT="$RAIZ/etc/letsencrypt"
DIR_ACME="$RAIZ/var/www/certbot"
DIR_SYSTEMD="$RAIZ/etc/systemd/system"

SIMULAR=0
ASUMIR_SI=0
# escribir_archivo deja aquí 1 si el archivo cambió (o cambiaría, al simular).
ARCHIVO_CAMBIO=0

# --- Mensajes -----------------------------------------------------------------

if [[ -t 1 && -z ${NO_COLOR:-} ]]; then
  C_ROJO=$'\e[31m' C_AMARILLO=$'\e[33m' C_VERDE=$'\e[32m' C_NEGRITA=$'\e[1m' C_FIN=$'\e[0m'
else
  C_ROJO='' C_AMARILLO='' C_VERDE='' C_NEGRITA='' C_FIN=''
fi

paso()  { printf '\n%s==> %s%s\n' "$C_NEGRITA" "$*" "$C_FIN"; }
info()  { printf '    %s\n' "$*"; }
listo() { printf '    %sok%s %s\n' "$C_VERDE" "$C_FIN" "$*"; }
aviso() { printf '%saviso:%s %s\n' "$C_AMARILLO" "$C_FIN" "$*" >&2; }
error() { printf '%serror:%s %s\n' "$C_ROJO" "$C_FIN" "$*" >&2; }

# morir <mensaje> [código]
morir() {
  error "$1"
  exit "${2:-1}"
}

# Para errores de uso: muestra el mensaje y cómo pedir ayuda.
uso_incorrecto() {
  error "$1"
  printf 'Prueba con: %s --ayuda\n' "$(basename "$0")" >&2
  exit 2
}

# requerir_valor <opción> <valor>: para opciones que necesitan un valor.
requerir_valor() {
  if [[ -z ${2-} || ${2-} == --* ]]; then
    uso_incorrecto "falta el valor de $1"
  fi
}

# --- Ejecución y simulación ---------------------------------------------------

mostrar_comando() {
  local texto
  printf -v texto '%q ' "$@"
  printf '%s\n' "${texto% }"
}

# ejecutar <comando ...>: lo corre, o solo lo muestra si se pidió --simular.
ejecutar() {
  if (( SIMULAR )); then
    printf '    [simular] %s\n' "$(mostrar_comando "$@")"
    return 0
  fi
  "$@"
}

# simulado <descripción>: para acciones que no son un solo comando.
simulado() {
  printf '    [simular] %s\n' "$*"
}

soy_root() {
  [[ $EUID -eq 0 ]]
}

requerir_root() {
  if soy_root || [[ -n $RAIZ ]]; then
    return 0
  fi
  if (( SIMULAR )); then
    aviso "no eres root; la ejecución real hay que hacerla con sudo"
    return 0
  fi
  morir "este script necesita permisos de root. Córrelo con sudo."
}

requerir_comando() {
  local c
  for c in "$@"; do
    if command -v "$c" >/dev/null 2>&1; then
      continue
    fi
    if (( SIMULAR )); then
      aviso "no encuentro el comando $c; la ejecución real lo necesita"
    else
      morir "no encuentro el comando $c. ¿Ya corriste preparar-servidor.sh?"
    fi
  done
}

# confirmar <pregunta>: pide escribir «si». Con --si no pregunta.
confirmar() {
  local respuesta
  if (( ASUMIR_SI )); then
    return 0
  fi
  if [[ ! -t 0 ]]; then
    error "hace falta confirmar y no hay una terminal. Si estás seguro, repite con --si"
    return 1
  fi
  read -r -p "$1 Escribe si para continuar: " respuesta
  respuesta=${respuesta,,}
  [[ $respuesta == si || $respuesta == sí ]]
}

# como_usuario <usuario> <comando ...>: corre el comando como otro usuario si hace falta.
como_usuario() {
  local usuario=$1
  shift
  if [[ $(id -un) == "$usuario" ]]; then
    ejecutar "$@"
  else
    ejecutar sudo -u "$usuario" -H -- "$@"
  fi
}

# --- Archivos -----------------------------------------------------------------

# ajustar <ruta> <modo> [usuario:grupo]: deja el modo y el dueño como se pide.
# El dueño solo se cambia si corremos como root.
ajustar() {
  local ruta=$1 modo=$2 propietario=${3-} actual
  if [[ ! -e $ruta ]]; then
    return 0
  fi
  actual=$(stat -c '%a' "$ruta" 2>/dev/null || echo "?")
  if [[ $actual != "$modo" ]]; then
    ejecutar chmod "$modo" "$ruta"
  fi
  if [[ -n $propietario ]] && soy_root; then
    actual=$(stat -c '%U:%G' "$ruta" 2>/dev/null || echo "?")
    if [[ $actual != "$propietario" ]]; then
      ejecutar chown "$propietario" "$ruta"
    fi
  fi
}

# crear_dir <ruta> <modo> [usuario:grupo]
crear_dir() {
  local ruta=$1 modo=$2 propietario=${3-}
  if [[ -d $ruta ]]; then
    ajustar "$ruta" "$modo" "$propietario"
    return 0
  fi
  if (( SIMULAR )); then
    simulado "crear la carpeta $ruta ($modo${propietario:+, de $propietario})"
    return 0
  fi
  mkdir -p "$ruta"
  ajustar "$ruta" "$modo" "$propietario"
}

# escribir_archivo <destino> <modo> [usuario:grupo] < contenido
# Escribe solo si el contenido cambió, a través de un temporal y mv, para que
# nadie lea un archivo a medio escribir.
escribir_archivo() {
  local destino=$1 modo=$2 propietario=${3-} contenido tmp
  contenido=$(cat; printf .)
  contenido=${contenido%.}
  ARCHIVO_CAMBIO=0
  if [[ -f $destino ]] && [[ "$(cat "$destino"; printf .)" == "$contenido." ]]; then
    ajustar "$destino" "$modo" "$propietario"
    info "sin cambios: $destino"
    return 0
  fi
  ARCHIVO_CAMBIO=1
  if (( SIMULAR )); then
    if [[ -e $destino ]]; then
      simulado "actualizar $destino ($modo)"
    else
      simulado "crear $destino ($modo)"
    fi
    return 0
  fi
  mkdir -p "$(dirname "$destino")"
  tmp=$(mktemp "$destino.XXXXXX")
  printf '%s' "$contenido" > "$tmp"
  chmod "$modo" "$tmp"
  if [[ -n $propietario ]] && soy_root; then
    chown "$propietario" "$tmp"
  fi
  mv -f "$tmp" "$destino"
  info "escrito: $destino"
}

# enlazar <destino> <enlace>: crea o corrige un enlace simbólico.
enlazar() {
  local destino=$1 enlace=$2
  if [[ -L $enlace && $(readlink "$enlace") == "$destino" ]]; then
    return 0
  fi
  ejecutar ln -sfn "$destino" "$enlace"
}

# tomar_candado <archivo>: evita que dos procesos trabajen la misma app a la vez.
tomar_candado() {
  if (( SIMULAR )); then
    return 0
  fi
  if ! command -v flock >/dev/null 2>&1; then
    aviso "no hay flock; no puedo impedir dos operaciones a la vez"
    return 0
  fi
  exec 9>"$1"
  if ! flock -n 9; then
    morir "ya hay otra operación en curso ($1). Espera a que termine."
  fi
}

# --- Apps ---------------------------------------------------------------------

# valor_app <app> <clave> [por_defecto]
valor_app() {
  leer_valor "$RAIZ_APPS/$1/app.conf" "$2" || printf '%s\n' "${3-}"
}

# cargar_app <app>: lee app.conf y deja los datos en variables APP_*.
cargar_app() {
  local app=$1 conf="$RAIZ_APPS/$1/app.conf"
  if [[ ! -f $conf ]]; then
    morir "no existe la app $app (falta $conf). Créala primero con nueva-app.sh." 2
  fi
  APP_NOMBRE=$app
  APP_DIR="$RAIZ_APPS/$app"
  APP_DOMINIO=$(valor_app "$app" DOMINIO)
  APP_PUERTO=$(valor_app "$app" PUERTO)
  APP_RUTA_SALUD=$(valor_app "$app" RUTA_SALUD /salud)
  APP_COMPARTIDOS=$(valor_app "$app" COMPARTIDOS)
  APP_COMANDO_MIGRAR=$(valor_app "$app" COMANDO_MIGRAR)
  APP_COMANDO_COMPILAR=$(valor_app "$app" COMANDO_COMPILAR)
}

# release_actual <dir_app>: nombre del release al que apunta current, o vacío.
release_actual() {
  local enlace="$1/current"
  if [[ -L $enlace ]]; then
    basename "$(readlink "$enlace")"
  fi
}

# listar_releases <dir_app>: los nombres de las carpetas de releases.
listar_releases() {
  local d
  for d in "$1"/releases/*/; do
    if [[ -d $d ]]; then
      basename "$d"
    fi
  done
}

# cambiar_current <dir_app> <release>: apunta current al release sin dejar un
# instante sin enlace (se crea uno temporal y se renombra encima).
cambiar_current() {
  local dir=$1 release=$2
  if (( SIMULAR )); then
    simulado "apuntar $dir/current a releases/$release"
    return 0
  fi
  ln -sfn "releases/$release" "$dir/.current-nuevo"
  mv -Tf "$dir/.current-nuevo" "$dir/current"
}

# probar_salud <puerto> <ruta> [intentos] [espera]: 0 si la app responde 2xx o 3xx.
probar_salud() {
  local puerto=$1 ruta=$2 intentos=${3:-$INTENTOS_SALUD} espera=${4:-$ESPERA_SALUD} i
  for (( i = 1; i <= intentos; i++ )); do
    if curl -fsS -o /dev/null --max-time 5 "http://127.0.0.1:${puerto}${ruta}" 2>/dev/null; then
      info "salud ok en el intento $i: http://127.0.0.1:${puerto}${ruta}"
      return 0
    fi
    if (( i < intentos )); then
      sleep "$espera"
    fi
  done
  return 1
}

# recargar_pm2 <dir_app>: arranca la app o la recarga sin cortar el servicio.
recargar_pm2() {
  local dir=$1
  ejecutar pm2 startOrReload "$dir/ecosystem.config.cjs" --update-env || return 1
  ejecutar pm2 save
}

# Si el script lo corre root, lo vuelve a lanzar como el usuario de despliegue,
# que es el dueño de los procesos de pm2.
reiniciar_como_despliegue() {
  if soy_root && [[ -z $RAIZ ]] && [[ $(id -un) != "$USUARIO_DESPLIEGUE" ]]; then
    info "cambiando al usuario $USUARIO_DESPLIEGUE"
    exec sudo -u "$USUARIO_DESPLIEGUE" -H -- "$0" "$@"
  fi
}

# pm2_resumen: una línea por proceso de pm2 con nombre, estado, reinicios y MB
# de memoria, separados por tabulador. Lee la salida de «pm2 jlist» por stdin.
pm2_resumen() {
  node -e '
    let datos = "";
    process.stdin.on("data", (c) => (datos += c)).on("end", () => {
      const inicio = datos.indexOf("[");
      if (inicio < 0) process.exit(1);
      for (const p of JSON.parse(datos.slice(inicio))) {
        const env = p.pm2_env || {};
        const mb = Math.round(((p.monit || {}).memory || 0) / 1048576);
        console.log([p.name, env.status, env.restart_time || 0, mb].join("\t"));
      }
    });'
}

# pm2_en_linea <app>: 0 si todas las instancias de la app están online.
pm2_en_linea() {
  pm2 jlist 2>/dev/null | pm2_resumen \
    | awk -F'\t' -v app="$1" '$1 == app { n++; if ($2 != "online") mal = 1 } END { exit !(n > 0 && !mal) }'
}

# exportar_env <archivo>: exporta las variables de un .env sin ejecutarlo.
# Pensado para correr dentro de un subshell.
exportar_env() {
  local archivo=$1 linea patron='^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*=(.*)$'
  [[ -r $archivo ]] || return 0
  while IFS= read -r linea || [[ -n $linea ]]; do
    linea=${linea%$'\r'}
    if [[ $linea =~ $patron ]]; then
      export "${BASH_REMATCH[2]}=$(quitar_comillas "${BASH_REMATCH[3]}")"
    fi
  done < "$archivo"
}

# anotar_historial <dir_app> <texto>: agrega una línea con fecha a despliegues.log.
anotar_historial() {
  if (( SIMULAR )); then
    return 0
  fi
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$2" >> "$1/despliegues.log"
}
