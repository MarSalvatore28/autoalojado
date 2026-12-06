#!/usr/bin/env bats
# Validación de nombres, dominios, puertos y demás datos de entrada.

setup() {
  load ayudante
  cargar_libs
}

# acepta <función> <valor ...>: falla mostrando el primer valor rechazado.
acepta() {
  local f=$1 v
  shift
  for v in "$@"; do
    if ! "$f" "$v" 2>/dev/null; then
      echo "$f rechazó \"$v\""
      return 1
    fi
  done
}

# rechaza <función> <valor ...>: falla mostrando el primer valor aceptado.
rechaza() {
  local f=$1 v
  shift
  for v in "$@"; do
    if "$f" "$v" 2>/dev/null; then
      echo "$f aceptó \"$v\""
      return 1
    fi
  done
}

@test "nombres de app válidos" {
  acepta validar_nombre_app ab teleconsulta mi-app app2 a1-b2 "$(printf 'a%.0s' {1..32})"
}

@test "nombres de app no válidos" {
  rechaza validar_nombre_app "" a Teleconsulta 1app -app app- "mi app" mi_app \
    "app/../x" "app;rm" "app.com" "$(printf 'a%.0s' {1..33})"
}

@test "el error de un nombre dice qué está mal" {
  run --separate-stderr validar_nombre_app "Mi App"
  [ "$status" -eq 1 ]
  [[ $stderr == *"nombre no válido"* ]]
}

@test "dominios válidos" {
  acepta validar_dominio ejemplo.com app.ejemplo.com a.b.c.ejemplo.ec mi-app.ejemplo.com \
    123.ejemplo.com "$(printf 'a%.0s' {1..63}).ejemplo.com"
}

@test "dominios no válidos" {
  rechaza validar_dominio "" ejemplo localhost http://ejemplo.com https://app.ejemplo.com \
    ejemplo.com/ App.Ejemplo.com -a.ejemplo.com a-.ejemplo.com 192.168.1.10 "*.ejemplo.com" \
    ejemplo..com ejemplo.com. "a b.com" "ejemplo.com;" "ejemplo.c" \
    "$(printf 'a%.0s' {1..64}).ejemplo.com" "ejemplo.com
otro.com"
}

@test "puertos válidos" {
  acepta validar_puerto 1024 3000 3001 8080 65535
}

@test "puertos no válidos" {
  rechaza validar_puerto "" 0 22 80 443 1023 65536 99999 03000 abc 3000a -1 " 3000" "30 00"
}

@test "ramas válidas" {
  acepta validar_rama main develop feature/chat v1.2.3 release-2026 fix_123
}

@test "ramas no válidas" {
  rechaza validar_rama "" -x a..b "a b" rama/ x.lock "a;b" /main "a//b" "a\$(id)"
}

@test "repositorios válidos" {
  acepta validar_repo https://github.com/MarSalvatore28/teleconsulta.git \
    git@github.com:usuario/repo.git ssh://git@ejemplo.com/repo.git /srv/git/repo.git file:///tmp/repo
}

@test "repositorios no válidos" {
  rechaza validar_repo "" ftp://ejemplo.com/repo repo "https://ejemplo.com/a b" -oProxyCommand=x
}

@test "rutas de salud" {
  acepta validar_ruta_salud / /salud /api/salud "/salud?completa=1" "/salud?a=1&b=2"
  rechaza validar_ruta_salud "" salud "/a b" "/salud;rm" "/salud\`id\`" "/salud\$x"
}

@test "tamaños, instancias y archivo de entrada" {
  acepta validar_tamano 10m 512k 1g 1048576 25M
  rechaza validar_tamano "" 0 10mb m -5 "10 m"
  acepta validar_instancias 1 2 16 max
  rechaza validar_instancias "" 0 100 -1 MAX todos
  acepta validar_script index.js src/servidor.js app.cjs dist/main.mjs
  rechaza validar_script "" /etc/x.js ../x.js src/../../x.js index.ts "a b.js" "-x.js"
}

@test "comandos de una sola línea" {
  acepta validar_comando "" "npm run migrar" "npx prisma migrate deploy"
  rechaza validar_comando "$(printf 'npm run a\nrm -rf /')"
}

@test "usuarios de Linux" {
  acepta validar_usuario despliegue deploy _svc app-1
  rechaza validar_usuario "" Root "1usuario" "a b" "usuario;id"
}

@test "nombre de la base de datos a partir de la app" {
  [ "$(nombre_base_datos mi-app)" = mi_app ]
  [ "$(nombre_base_datos teleconsulta)" = teleconsulta ]
  [ "$(nombre_base_datos a-b-c)" = a_b_c ]
}

@test "extrae la llave de una línea de authorized_keys" {
  llave="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEjemploDeLlavePublica0123456789abcdef yo@laptop"
  [ "$(extraer_llave_ssh "$llave")" = "$llave" ]
  # Proveedores que bloquean root con un comando antes de la llave.
  run extraer_llave_ssh "no-port-forwarding,command=\"echo 'Entra como ubuntu';exit 142\" $llave"
  [ "$status" -eq 0 ]
  [ "$output" = "$llave" ]
  run extraer_llave_ssh "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQ=="
  [ "$status" -eq 0 ]
}

@test "no confunde comentarios ni basura con llaves" {
  rechaza extraer_llave_ssh "" "   " "# ssh-ed25519 AAAAC3Nza yo@laptop" "hola mundo" "ssh-ed25519" "ssh-dss AAAAB3"
}

@test "cuenta las llaves válidas de un archivo" {
  printf '# llaves\nssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIA yo@a\n\nbasura\necdsa-sha2-nistp256 AAAAE2VjZHNh yo@b\r\n' \
    > "$BATS_TEST_TMPDIR/authorized_keys"
  [ "$(contar_llaves "$BATS_TEST_TMPDIR/authorized_keys")" = 2 ]
  [ "$(contar_llaves "$BATS_TEST_TMPDIR/no-existe")" = 0 ]
}

@test "leer_valor: comillas, export, CRLF, repetidos y claves que faltan" {
  printf 'A=uno\nB="dos con espacios"\nexport C=tres\nD=\x27cuatro\x27\nE=cinco\r\nA=seis\n# F=no\n' \
    > "$BATS_TEST_TMPDIR/conf"
  [ "$(leer_valor "$BATS_TEST_TMPDIR/conf" A)" = seis ]
  [ "$(leer_valor "$BATS_TEST_TMPDIR/conf" B)" = "dos con espacios" ]
  [ "$(leer_valor "$BATS_TEST_TMPDIR/conf" C)" = tres ]
  [ "$(leer_valor "$BATS_TEST_TMPDIR/conf" D)" = cuatro ]
  [ "$(leer_valor "$BATS_TEST_TMPDIR/conf" E)" = cinco ]
  run leer_valor "$BATS_TEST_TMPDIR/conf" F
  [ "$status" -eq 1 ]
  run leer_valor "$BATS_TEST_TMPDIR/no-existe" A
  [ "$status" -eq 1 ]
}

@test "leer_valor no ejecuta lo que hay en el archivo" {
  printf 'A=$(touch %s/ejecutado)\n' "$BATS_TEST_TMPDIR" > "$BATS_TEST_TMPDIR/conf"
  run leer_valor "$BATS_TEST_TMPDIR/conf" A
  [ "$status" -eq 0 ]
  [ ! -e "$BATS_TEST_TMPDIR/ejecutado" ]
}

@test "texto_con_valor reemplaza, agrega y quita repetidos sin tocar lo demás" {
  entrada=$'# comentario\nA=1\nDATABASE_URL=vieja\nB=2\nDATABASE_URL=otra'
  run texto_con_valor DATABASE_URL nueva <<<"$entrada"
  [ "$status" -eq 0 ]
  [ "$output" = $'# comentario\nA=1\nDATABASE_URL=nueva\nB=2' ]
  run texto_con_valor C 3 <<<$'A=1'
  [ "$output" = $'A=1\nC=3' ]
}

@test "buscar_app_por_valor encuentra qué app usa un puerto" {
  raiz="$BATS_TEST_TMPDIR/apps"
  mkdir -p "$raiz/uno" "$raiz/dos"
  printf 'PUERTO=3001\nDOMINIO=uno.ejemplo.com\n' > "$raiz/uno/app.conf"
  printf 'PUERTO=3002\nDOMINIO=dos.ejemplo.com\n' > "$raiz/dos/app.conf"
  [ "$(buscar_app_por_valor "$raiz" PUERTO 3002)" = dos ]
  [ "$(buscar_app_por_valor "$raiz" DOMINIO uno.ejemplo.com)" = uno ]
  run buscar_app_por_valor "$raiz" PUERTO 3003
  [ "$status" -eq 1 ]
  # La propia app no cuenta como ocupante.
  run buscar_app_por_valor "$raiz" PUERTO 3001 uno
  [ "$status" -eq 1 ]
}
