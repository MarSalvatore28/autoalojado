#!/usr/bin/env bats
# preparar-servidor.sh sobre un servidor de mentira.

setup() {
  load ayudante
  preparar_raiz_falsa
  LLAVE="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEjemploDeLlave yo@laptop"
  SSHD="$AUTOALOJADO_RAIZ/etc/ssh/sshd_config.d/00-autoalojado.conf"
  AUTORIZADAS="$AUTOALOJADO_RAIZ/home/$USUARIO_DESPLIEGUE/.ssh/authorized_keys"
}

@test "copia las llaves de root sin las opciones del proveedor y cierra SSH" {
  mkdir -p "$AUTOALOJADO_RAIZ/root/.ssh"
  printf 'no-port-forwarding,command="echo usa otro usuario;exit 142" %s\n' "$LLAVE" \
    > "$AUTOALOJADO_RAIZ/root/.ssh/authorized_keys"
  run "$RAIZ_REPO/preparar-servidor.sh" --si
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(cat "$AUTORIZADAS")" = "$LLAVE" ]
  grep -qx 'PermitRootLogin no' "$SSHD"
  grep -qx 'PasswordAuthentication no' "$SSHD"
  grep -q '^sshd -t' "$LLAMADAS"
}

@test "sin ninguna llave no toca SSH" {
  run "$RAIZ_REPO/preparar-servidor.sh" --si
  [ "$status" -eq 0 ]
  [ ! -e "$SSHD" ]
  [[ $output == *"te quedarías sin acceso"* ]]
  run ! grep -q '^sshd' "$LLAMADAS"
}

@test "sin confirmar no toca SSH" {
  run "$RAIZ_REPO/preparar-servidor.sh" --llave "$LLAVE" < /dev/null
  [ "$status" -eq 0 ]
  [ ! -e "$SSHD" ]
  [ -f "$AUTORIZADAS" ]
  [[ $output == *"no se cambió SSH"* ]]
}

@test "si sshd rechaza la configuración, la quita" {
  crear_stub sshd 'exit 1'
  run "$RAIZ_REPO/preparar-servidor.sh" --si --llave "$LLAVE"
  [ "$status" -eq 1 ]
  [ ! -e "$SSHD" ]
}

@test "correrlo dos veces deja todo igual y no duplica llaves" {
  run "$RAIZ_REPO/preparar-servidor.sh" --si --llave "$LLAVE"
  [ "$status" -eq 0 ]
  antes=$(huella)
  run "$RAIZ_REPO/preparar-servidor.sh" --si --llave "$LLAVE"
  [ "$status" -eq 0 ]
  [ "$(huella)" = "$antes" ]
  [ "$(grep -c . "$AUTORIZADAS")" -eq 1 ]
}

@test "conserva lo que ya había en /etc/autoalojado.conf" {
  run "$RAIZ_REPO/preparar-servidor.sh" --si --llave "$LLAVE"
  sed -i 's|^RCLONE_DESTINO=.*|RCLONE_DESTINO=b2:respaldos|' "$AUTOALOJADO_RAIZ/etc/autoalojado.conf"
  run "$RAIZ_REPO/preparar-servidor.sh" --si --llave "$LLAVE" --correo yo@ejemplo.com
  [ "$status" -eq 0 ]
  grep -qx 'RCLONE_DESTINO=b2:respaldos' "$AUTOALOJADO_RAIZ/etc/autoalojado.conf"
  grep -qx 'CORREO_CERTBOT=yo@ejemplo.com' "$AUTOALOJADO_RAIZ/etc/autoalojado.conf"
}

@test "se niega a correr en algo que no sea Ubuntu 22.04 o 24.04" {
  printf 'ID=debian\nVERSION_ID="12"\n' > "$AUTOALOJADO_RAIZ/etc/os-release"
  run "$RAIZ_REPO/preparar-servidor.sh" --si
  [ "$status" -eq 1 ]
  [[ $output == *"Ubuntu 22.04 o 24.04"* ]]
  run ! grep -q '^apt-get' "$LLAMADAS"
}

@test "datos no válidos terminan con código 2" {
  run "$RAIZ_REPO/preparar-servidor.sh" --llave "no es una llave"
  [ "$status" -eq 2 ]
  run "$RAIZ_REPO/preparar-servidor.sh" --usuario "Root"
  [ "$status" -eq 2 ]
  run "$RAIZ_REPO/preparar-servidor.sh" --correo "sin-arroba"
  [ "$status" -eq 2 ]
  run "$RAIZ_REPO/preparar-servidor.sh" --node abc
  [ "$status" -eq 2 ]
  run "$RAIZ_REPO/preparar-servidor.sh" --usuario
  [ "$status" -eq 2 ]
}
