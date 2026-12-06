#!/usr/bin/env bash
# Deja listo un VPS con Ubuntu 22.04 o 24.04 recién creado: usuario de despliegue,
# firewall, fail2ban, actualizaciones de seguridad, Node, pm2, nginx, certbot y
# Docker. Se corre una vez por servidor; si se corre de nuevo, solo completa lo
# que falte.
set -euo pipefail

DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/comun.sh
source "$DIR/lib/comun.sh"

uso() {
  cat <<EOF
Uso: sudo ./preparar-servidor.sh [opciones]

Prepara el servidor para publicar apps Node.js. Se corre como root una sola vez.

Opciones:
  --usuario NOMBRE       usuario de despliegue (por defecto: $USUARIO_DESPLIEGUE)
  --llave "ssh-ed25519 AAAA... yo@laptop"
                         llave pública para el usuario de despliegue
  --llave-archivo RUTA   lo mismo, leída de un archivo
  --correo CORREO        correo para Let's Encrypt
  --zona-horaria ZONA    por ejemplo America/Guayaquil
  --node VERSION         versión mayor de Node (22, 24...). Por defecto, la LTS
  --sin-ssh              no tocar la configuración de SSH
  --si                   no preguntar antes de cambiar SSH
  --simular              mostrar lo que haría sin cambiar nada
  --ayuda                mostrar esta ayuda

Si no das una llave, se copian las de /root/.ssh/authorized_keys y las del
usuario que llamó a sudo.
Antes de quitar el ingreso como root y con contraseña, el script revisa que el
usuario de despliegue tenga al menos una llave y pide confirmación.
EOF
}

LLAVE=""
LLAVE_ARCHIVO=""
CORREO=$CORREO_CERTBOT
ZONA=""
VERSION_NODE=lts
ENDURECER_SSH=1

while (( $# )); do
  case $1 in
    --usuario) requerir_valor "$1" "${2-}"; USUARIO_DESPLIEGUE=$2; shift 2 ;;
    --llave) requerir_valor "$1" "${2-}"; LLAVE=$2; shift 2 ;;
    --llave-archivo) requerir_valor "$1" "${2-}"; LLAVE_ARCHIVO=$2; shift 2 ;;
    --correo) requerir_valor "$1" "${2-}"; CORREO=$2; shift 2 ;;
    --zona-horaria) requerir_valor "$1" "${2-}"; ZONA=$2; shift 2 ;;
    --node) requerir_valor "$1" "${2-}"; VERSION_NODE=$2; shift 2 ;;
    --sin-ssh) ENDURECER_SSH=0; shift ;;
    --si) ASUMIR_SI=1; shift ;;
    --simular) SIMULAR=1; shift ;;
    --ayuda|-h) uso; exit 0 ;;
    *) uso_incorrecto "opción desconocida: $1" ;;
  esac
done

validar_usuario "$USUARIO_DESPLIEGUE" || exit 2
if [[ $VERSION_NODE != lts && ! $VERSION_NODE =~ ^[0-9]{2}$ ]]; then
  uso_incorrecto "versión de Node no válida: $VERSION_NODE (usa lts o un número como 22)"
fi
if [[ -n $CORREO && ! $CORREO =~ ^[^@[:space:]]+@[^@[:space:]]+\.[a-z]{2,}$ ]]; then
  uso_incorrecto "correo no válido: $CORREO"
fi
if [[ -n $ZONA && ! -e /usr/share/zoneinfo/$ZONA ]]; then
  uso_incorrecto "zona horaria desconocida: $ZONA"
fi
if [[ -n $LLAVE ]] && ! extraer_llave_ssh "$LLAVE" >/dev/null; then
  uso_incorrecto "la llave no parece una llave pública de SSH"
fi
if [[ -n $LLAVE_ARCHIVO && ! -r $LLAVE_ARCHIVO ]]; then
  uso_incorrecto "no puedo leer $LLAVE_ARCHIVO"
fi

requerir_root
if (( SIMULAR )); then
  info "Modo simulación: no se cambia nada."
fi

U=$USUARIO_DESPLIEGUE
if [[ -n $RAIZ ]]; then
  HOME_U="$RAIZ/home/$U"
else
  HOME_U=$(getent passwd "$U" | cut -d: -f6 || true)
  HOME_U=${HOME_U:-/home/$U}
fi

# --- Sistema ------------------------------------------------------------------

paso "Sistema"
SO_ID=$(leer_valor "$RAIZ/etc/os-release" ID || true)
SO_VERSION=$(leer_valor "$RAIZ/etc/os-release" VERSION_ID || true)
SO_NOMBRE=$(leer_valor "$RAIZ/etc/os-release" VERSION_CODENAME || true)
if [[ $SO_ID != ubuntu || ! $SO_VERSION =~ ^(22\.04|24\.04)$ ]]; then
  morir "este script es para Ubuntu 22.04 o 24.04 y el servidor tiene ${SO_ID:-?} ${SO_VERSION:-?}"
fi
listo "Ubuntu $SO_VERSION ($SO_NOMBRE)"

export DEBIAN_FRONTEND=noninteractive
ejecutar apt-get update -q
ejecutar apt-get install -y -q ca-certificates curl gnupg git openssl ufw \
  fail2ban python3-systemd unattended-upgrades nginx certbot sqlite3

if [[ -n $ZONA ]]; then
  ejecutar timedatectl set-timezone "$ZONA"
fi

# --- Usuario de despliegue ----------------------------------------------------

paso "Usuario $U"
if id -u "$U" >/dev/null 2>&1; then
  listo "el usuario ya existe"
else
  ejecutar adduser --disabled-password --gecos "" "$U"
fi

# Sin contraseña, sudo tiene que funcionar sin pedirla.
SUDOERS="$RAIZ/etc/sudoers.d/autoalojado-$U"
escribir_archivo "$SUDOERS" 440 root:root <<<"$U ALL=(ALL) NOPASSWD:ALL"
if (( ARCHIVO_CAMBIO )) && command -v visudo >/dev/null 2>&1; then
  if ! ejecutar visudo -cf "$SUDOERS" >/dev/null; then
    ejecutar rm -f "$SUDOERS"
    morir "el archivo de sudoers quedó mal y lo borré: $SUDOERS"
  fi
fi

paso "Llave SSH de $U"
AUTORIZADAS="$HOME_U/.ssh/authorized_keys"
FUENTE=""
if [[ -n $LLAVE ]]; then
  FUENTE=$LLAVE
elif [[ -n $LLAVE_ARCHIVO ]]; then
  FUENTE=$(cat "$LLAVE_ARCHIVO")
elif (( $(contar_llaves "$AUTORIZADAS") == 0 )); then
  # Las llaves con las que se entra hoy: las de root y, si se usó sudo, las de ese usuario.
  ORIGENES=("$RAIZ/root/.ssh/authorized_keys")
  if [[ -n ${SUDO_USER:-} && $SUDO_USER != root && -z $RAIZ ]]; then
    ORIGENES+=("$(getent passwd "$SUDO_USER" | cut -d: -f6)/.ssh/authorized_keys")
  fi
  for origen in "${ORIGENES[@]}"; do
    if [[ -r $origen ]]; then
      info "copio las llaves de $origen"
      FUENTE+=$(cat "$origen")$'\n'
    fi
  done
fi

ACTUALES=""
if [[ -r $AUTORIZADAS ]]; then
  ACTUALES=$(cat "$AUTORIZADAS")
fi
NUEVAS=$ACTUALES
while IFS= read -r linea; do
  if llave=$(extraer_llave_ssh "$linea") && ! grep -qxF -- "$llave" <<<"$NUEVAS"; then
    NUEVAS+=${NUEVAS:+$'\n'}$llave
  fi
done <<<"$FUENTE"

crear_dir "$HOME_U/.ssh" 700 "$U:$U"
if [[ -n $NUEVAS ]]; then
  escribir_archivo "$AUTORIZADAS" 600 "$U:$U" <<<"$NUEVAS"
fi
LLAVES=$(contar_llaves "$AUTORIZADAS")
if (( SIMULAR )) && [[ -n $NUEVAS ]]; then
  LLAVES=$(printf '%s\n' "$NUEVAS" | grep -c . || true)
fi
if (( LLAVES > 0 )); then
  listo "$U tiene $LLAVES llave(s) autorizada(s)"
else
  aviso "$U no tiene ninguna llave. Repite con --llave \"ssh-ed25519 ...\""
fi

# --- Firewall, fail2ban y actualizaciones -------------------------------------

paso "Firewall (ufw)"
ejecutar ufw default deny incoming
ejecutar ufw default allow outgoing
ejecutar ufw allow 22/tcp
ejecutar ufw allow 80/tcp
ejecutar ufw allow 443/tcp
ejecutar ufw --force enable

paso "fail2ban"
escribir_archivo "$RAIZ/etc/fail2ban/jail.d/autoalojado.local" 644 root:root \
  < "$DIR_PLANTILLAS/fail2ban-autoalojado.local"
if (( ARCHIVO_CAMBIO )); then
  ejecutar systemctl restart fail2ban
fi
ejecutar systemctl enable --now fail2ban

paso "Actualizaciones automáticas de seguridad"
escribir_archivo "$RAIZ/etc/apt/apt.conf.d/20auto-upgrades" 644 root:root \
  < "$DIR_PLANTILLAS/20auto-upgrades"
ejecutar systemctl enable --now unattended-upgrades

# --- Node y pm2 ---------------------------------------------------------------

paso "Node.js"
if command -v node >/dev/null 2>&1 \
  && [[ -e $RAIZ/etc/apt/sources.list.d/nodesource.list || -e $RAIZ/etc/apt/sources.list.d/nodesource.sources ]]; then
  listo "Node $(node --version) ya está instalado desde NodeSource"
else
  if (( SIMULAR )); then
    simulado "descargar y correr https://deb.nodesource.com/setup_${VERSION_NODE}.x"
  else
    instalador=$(mktemp)
    curl -fsSL "https://deb.nodesource.com/setup_${VERSION_NODE}.x" -o "$instalador"
    bash "$instalador"
    rm -f "$instalador"
  fi
  ejecutar apt-get install -y -q nodejs
fi

paso "pm2"
if command -v pm2 >/dev/null 2>&1; then
  listo "pm2 ya está instalado"
else
  ejecutar npm install -g pm2
fi
if [[ -f $DIR_SYSTEMD/pm2-$U.service ]]; then
  listo "pm2 ya arranca con el sistema para $U"
else
  ejecutar pm2 startup systemd -u "$U" --hp "$HOME_U"
fi
ejecutar systemctl enable --now "pm2-$U"
if [[ -d $HOME_U/.pm2/modules/pm2-logrotate ]]; then
  listo "pm2-logrotate ya está instalado"
else
  como_usuario "$U" pm2 install pm2-logrotate
fi
como_usuario "$U" pm2 save

# --- nginx y certbot ----------------------------------------------------------

paso "nginx"
crear_dir "$DIR_ACME" 755
if [[ -L $DIR_NGINX/sites-enabled/default ]]; then
  ejecutar rm -f "$DIR_NGINX/sites-enabled/default"
fi
crear_dir "$DIR_NGINX/sites-available" 755
crear_dir "$DIR_NGINX/sites-enabled" 755
crear_dir "$DIR_NGINX/conf.d" 755
escribir_archivo "$DIR_NGINX/sites-available/autoalojado-defecto" 644 root:root \
  < "$DIR_PLANTILLAS/nginx-defecto.conf"
enlazar "$DIR_NGINX/sites-available/autoalojado-defecto" "$DIR_NGINX/sites-enabled/autoalojado-defecto"
escribir_archivo "$DIR_NGINX/conf.d/autoalojado.conf" 644 root:root \
  < "$DIR_PLANTILLAS/nginx-comun.conf"
ejecutar nginx -t
ejecutar systemctl enable nginx
ejecutar systemctl reload-or-restart nginx

paso "certbot"
ejecutar systemctl enable --now certbot.timer

# --- Docker -------------------------------------------------------------------

paso "Docker"
if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  listo "Docker y docker compose ya están instalados"
else
  ARQ=$(dpkg --print-architecture 2>/dev/null || echo amd64)
  crear_dir "$RAIZ/etc/apt/keyrings" 755
  if (( SIMULAR )); then
    simulado "descargar la llave de https://download.docker.com/linux/ubuntu/gpg"
  else
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o "$RAIZ/etc/apt/keyrings/docker.asc"
    chmod 644 "$RAIZ/etc/apt/keyrings/docker.asc"
  fi
  escribir_archivo "$RAIZ/etc/apt/sources.list.d/docker.list" 644 root:root \
    <<<"deb [arch=$ARQ signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $SO_NOMBRE stable"
  ejecutar apt-get update -q
  ejecutar apt-get install -y -q docker-ce docker-ce-cli containerd.io \
    docker-buildx-plugin docker-compose-plugin
fi
ejecutar systemctl enable --now docker

# --- Configuración de autoalojado ---------------------------------------------

paso "Configuración en $ARCHIVO_CONFIG"
if [[ -r $ARCHIVO_CONFIG ]]; then
  CONFIG=$(cat "$ARCHIVO_CONFIG")
else
  CONFIG=$(cat "$DIR_PLANTILLAS/autoalojado.conf")
fi
CONFIG=$(texto_con_valor USUARIO_DESPLIEGUE "$U" <<<"$CONFIG")
if [[ -n $CORREO ]]; then
  CONFIG=$(texto_con_valor CORREO_CERTBOT "$CORREO" <<<"$CONFIG")
fi
crear_dir "$(dirname "$ARCHIVO_CONFIG")" 755
escribir_archivo "$ARCHIVO_CONFIG" 644 root:root <<<"$CONFIG"
crear_dir "$RAIZ_APPS" 755 "$U:$U"

# --- SSH ----------------------------------------------------------------------
# Va al final: si algo falla antes, el servidor sigue aceptando el acceso de siempre.

SSH_PENDIENTE=0
if (( ENDURECER_SSH )); then
  paso "SSH: sin root y sin contraseñas"
  SSHD="$RAIZ/etc/ssh/sshd_config.d/00-autoalojado.conf"
  if [[ -f $SSHD ]] && cmp -s "$SSHD" "$DIR_PLANTILLAS/sshd-autoalojado.conf"; then
    listo "SSH ya estaba configurado así"
  elif (( LLAVES == 0 )); then
    aviso "no cambio SSH porque $U no tiene llaves: te quedarías sin acceso"
    SSH_PENDIENTE=1
  else
    info "Se va a desactivar el ingreso como root y con contraseña."
    info "Antes, abre OTRA terminal y comprueba que entras con: ssh $U@<ip-del-servidor>"
    info "No cierres esta sesión hasta comprobarlo."
    if confirmar "¿Ya entraste como $U con tu llave?"; then
      crear_dir "$(dirname "$SSHD")" 755
      escribir_archivo "$SSHD" 644 root:root < "$DIR_PLANTILLAS/sshd-autoalojado.conf"
      crear_dir "$RAIZ/run/sshd" 755
      if ! ejecutar sshd -t; then
        ejecutar rm -f "$SSHD"
        morir "sshd rechazó la configuración; la quité y SSH queda como estaba"
      fi
      if ! ejecutar systemctl reload ssh 2>/dev/null; then
        ejecutar systemctl restart ssh
      fi
      listo "root y las contraseñas ya no pueden entrar por SSH"
    else
      aviso "no se cambió SSH. Cuando lo hayas comprobado, corre de nuevo este script."
      SSH_PENDIENTE=1
    fi
  fi
fi

paso "Listo"
if (( SIMULAR )); then
  info "Fue una simulación; no se cambió nada."
  exit 0
fi
info "Siguientes pasos:"
info "  1. Entra como $U: ssh $U@<ip-del-servidor>"
info "  2. Levanta Postgres si lo vas a usar (ver postgres/ en el README)."
info "  3. Crea tu primera app: sudo ./nueva-app.sh <nombre> <dominio> <puerto>"
if (( SSH_PENDIENTE )); then
  aviso "SSH todavía acepta root o contraseñas."
fi
