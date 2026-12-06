# Funciones compartidas por las pruebas. Se carga con «load ayudante».

bats_require_minimum_version 1.5.0

RAIZ_REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
PLANTILLAS="$RAIZ_REPO/plantillas"
export NO_COLOR=1

cargar_libs() {
  # shellcheck source=lib/config.sh
  source "$RAIZ_REPO/lib/config.sh"
  # shellcheck source=lib/plantillas.sh
  source "$RAIZ_REPO/lib/plantillas.sh"
  # shellcheck source=lib/validar.sh
  source "$RAIZ_REPO/lib/validar.sh"
  # shellcheck source=lib/rotacion.sh
  source "$RAIZ_REPO/lib/rotacion.sh"
}

# Crea un servidor de mentira: una carpeta que hace de / y comandos falsos que
# anotan cada llamada en $LLAMADAS en vez de tocar el sistema.
preparar_raiz_falsa() {
  export AUTOALOJADO_RAIZ="$BATS_TEST_TMPDIR/raiz"
  export USUARIO_DESPLIEGUE
  USUARIO_DESPLIEGUE="$(id -un)"
  export INTENTOS_SALUD=2 ESPERA_SALUD=0
  export STUBS="$BATS_TEST_TMPDIR/stubs"
  export LLAMADAS="$BATS_TEST_TMPDIR/llamadas.log"
  mkdir -p "$AUTOALOJADO_RAIZ/etc" "$AUTOALOJADO_RAIZ/srv/apps" "$STUBS"
  : > "$LLAMADAS"
  printf 'ID=ubuntu\nVERSION_ID="24.04"\nVERSION_CODENAME=noble\n' > "$AUTOALOJADO_RAIZ/etc/os-release"

  local c
  for c in apt-get adduser ufw systemctl timedatectl visudo sshd nginx certbot \
    npm rclone ss sudo dpkg chown systemd-analyze ssh-keygen; do
    crear_stub "$c"
  done
  crear_stub docker '
case "$*" in
  *inspect*) echo healthy ;;
  *"-tAc SELECT datname"*) echo app_demo ;;
esac'
  crear_stub git '
if [[ $1 == clone ]]; then
  destino=${@: -1}
  mkdir -p "$destino"
  echo "{\"name\":\"demo\"}" > "$destino/package.json"
  echo "{}" > "$destino/package-lock.json"
  echo "console.log(1)" > "$destino/index.js"
  mkdir -p "$destino/.git"
elif [[ $1 == -C && $3 == rev-parse ]]; then
  echo abc1234
fi'
  crear_stub pm2 '
if [[ $1 == jlist ]]; then
  echo "[{\"name\":\"demo\",\"pm2_env\":{\"status\":\"online\",\"restart_time\":0},\"monit\":{\"memory\":0}}]"
fi'
  crear_stub curl '
if [[ -e "$BATS_TEST_TMPDIR/salud-falla" ]]; then exit 22; fi'
  export PATH="$STUBS:$PATH"
}

# crear_stub <comando> [código bash]
crear_stub() {
  local nombre=$1 cuerpo=${2-}
  {
    echo '#!/usr/bin/env bash'
    echo "printf '%s\n' \"$nombre \$*\" >> \"\$LLAMADAS\""
    echo "$cuerpo"
    echo 'exit 0'
  } > "$STUBS/$nombre"
  chmod +x "$STUBS/$nombre"
}

# Crea una app ya dada de alta, como la dejaría nueva-app.sh.
crear_app_falsa() {
  local nombre=${1:-demo} puerto=${2:-3001} dir="$AUTOALOJADO_RAIZ/srv/apps/${1:-demo}"
  mkdir -p "$dir/releases" "$dir/shared" "$dir/logs"
  printf 'SECRETO=x\n' > "$dir/shared/.env"
  cat > "$dir/app.conf" <<EOF
NOMBRE=$nombre
DOMINIO=$nombre.ejemplo.com
PUERTO=$puerto
RUTA_SALUD=/salud
COMPARTIDOS="uploads"
COMANDO_MIGRAR=""
COMANDO_COMPILAR=""
EOF
  echo "module.exports = {}" > "$dir/ecosystem.config.cjs"
}

# Huella de todo lo que hay bajo la raíz falsa: rutas, tamaños y contenido.
huella() {
  (
    cd "$AUTOALOJADO_RAIZ"
    find . | LC_ALL=C sort
    find . -type f -exec md5sum {} + | LC_ALL=C sort
  )
}

# ¿Este sistema crea enlaces simbólicos de verdad? (Git Bash en Windows no siempre.)
hay_enlaces() {
  local d="$BATS_TEST_TMPDIR/prueba-enlace"
  mkdir -p "$d"
  : > "$d/a"
  ln -s a "$d/b" 2>/dev/null && [[ -L $d/b ]]
}

requerir_enlaces() {
  if ! hay_enlaces; then
    skip "este sistema no crea enlaces simbólicos (corre en CI)"
  fi
}
