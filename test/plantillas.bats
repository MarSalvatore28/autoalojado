#!/usr/bin/env bats
# Relleno de plantillas.

setup() {
  load ayudante
  cargar_libs
}

@test "nginx-app.conf queda sin marcadores y con los valores puestos" {
  run --separate-stderr rellenar_plantilla "$PLANTILLAS/nginx-app.conf" \
    NOMBRE=teleconsulta DOMINIO=app.ejemplo.com PUERTO=3001 TAMANO_SUBIDA=25m CACHE_ESTATICOS=7d
  [ "$status" -eq 0 ]
  [[ $output != *"{{"* ]]
  [[ $output == *"upstream app_teleconsulta {"* ]]
  [[ $output == *"server 127.0.0.1:3001;"* ]]
  [[ $output == *"server_name app.ejemplo.com;"* ]]
  [[ $output == *"ssl_certificate     /etc/letsencrypt/live/app.ejemplo.com/fullchain.pem;"* ]]
  [[ $output == *"client_max_body_size 25m;"* ]]
  # La caché por defecto solo vale si la app no manda su propio Cache-Control.
  [[ $output == *'map $upstream_http_cache_control $caducidad_3001 {'* ]]
  [[ $output == *'""      7d;'* ]]
  [[ $output == *'expires $caducidad_3001;'* ]]
}

@test "nginx-app.conf trae WebSocket, encabezados de seguridad y gzip" {
  run rellenar_plantilla "$PLANTILLAS/nginx-app.conf" \
    NOMBRE=demo DOMINIO=app.ejemplo.com PUERTO=3001 TAMANO_SUBIDA=10m CACHE_ESTATICOS=7d
  [ "$status" -eq 0 ]
  [[ $output == *'proxy_set_header Upgrade $http_upgrade;'* ]]
  [[ $output == *'proxy_set_header Connection $conexion_upgrade;'* ]]
  [[ $output == *"Strict-Transport-Security"* ]]
  [[ $output == *"X-Content-Type-Options"* ]]
  [[ $output == *"gzip on;"* ]]
  # Las variables de nginx no se confunden con marcadores.
  [[ $output == *'return 301 https://$host$request_uri;'* ]]
}

@test "la plantilla de nginx-comun define la variable que usa el sitio" {
  grep -q 'map $http_upgrade $conexion_upgrade' "$PLANTILLAS/nginx-comun.conf"
}

@test "nginx-acme.conf queda sin marcadores" {
  run rellenar_plantilla "$PLANTILLAS/nginx-acme.conf" DOMINIO=app.ejemplo.com
  [ "$status" -eq 0 ]
  [[ $output != *"{{"* ]]
  [[ $output == *"server_name app.ejemplo.com;"* ]]
  [[ $output != *"443"* ]]
}

@test "ecosystem.config.cjs queda sin marcadores" {
  run rellenar_plantilla "$PLANTILLAS/ecosystem.config.cjs" \
    NOMBRE=teleconsulta DIR_APP=/srv/apps/teleconsulta SCRIPT=index.js INSTANCIAS=1 \
    PUERTO=3001 MEMORIA_MAXIMA=400M
  [ "$status" -eq 0 ]
  [[ $output != *"{{"* ]]
  [[ $output == *"name: 'teleconsulta'"* ]]
  [[ $output == *"cwd: '/srv/apps/teleconsulta/current'"* ]]
  [[ $output == *"instances: 1,"* ]]
  [[ $output == *"PORT: '3001'"* ]]
}

@test "ecosystem.config.cjs relleno es JavaScript válido" {
  if ! command -v node >/dev/null; then
    skip "no hay node"
  fi
  rellenar_plantilla "$PLANTILLAS/ecosystem.config.cjs" \
    NOMBRE=demo DIR_APP=/srv/apps/demo SCRIPT=src/servidor.js INSTANCIAS="'max'" \
    PUERTO=3001 MEMORIA_MAXIMA=400M > "$BATS_TEST_TMPDIR/ecosystem.config.cjs"
  run node -e '
    const c = require(process.argv[1]);
    const a = c.apps[0];
    if (a.name !== "demo" || a.instances !== "max" || a.env.PORT !== "3001") process.exit(1);
  ' "$BATS_TEST_TMPDIR/ecosystem.config.cjs"
  [ "$status" -eq 0 ]
}

@test "env.ejemplo y las unidades de systemd quedan sin marcadores" {
  run rellenar_plantilla "$PLANTILLAS/env.ejemplo" NOMBRE=demo DIR_APP=/srv/apps/demo PUERTO=3001
  [ "$status" -eq 0 ]
  [[ $output != *"{{"* ]]
  run rellenar_plantilla "$PLANTILLAS/respaldo-postgres.service" \
    SCRIPT_RESPALDO=/opt/autoalojado/postgres/respaldo-postgres.sh
  [ "$status" -eq 0 ]
  [[ $output == *"ExecStart=/opt/autoalojado/postgres/respaldo-postgres.sh"* ]]
  run rellenar_plantilla "$PLANTILLAS/respaldo-postgres.timer" HORARIO='*-*-* 03:15:00'
  [ "$status" -eq 0 ]
  [[ $output == *"OnCalendar=*-*-* 03:15:00"* ]]
  run rellenar_plantilla "$PLANTILLAS/respaldo-archivos.service" NOMBRE=contesta \
    SCRIPT_RESPALDO=/opt/autoalojado/archivos/respaldo-archivos.sh
  [ "$status" -eq 0 ]
  [[ $output == *"ExecStart=/opt/autoalojado/archivos/respaldo-archivos.sh contesta"* ]]
  run rellenar_plantilla "$PLANTILLAS/respaldo-archivos.timer" NOMBRE=contesta HORARIO='*-*-* 03:45:00'
  [ "$status" -eq 0 ]
  [[ $output == *"OnCalendar=*-*-* 03:45:00"* ]]
  [[ $output == *"Persistent=true"* ]]
}

@test "ninguna plantilla usa un marcador que los scripts no conozcan" {
  conocidos=" NOMBRE DOMINIO PUERTO TAMANO_SUBIDA CACHE_ESTATICOS DIR_APP SCRIPT INSTANCIAS MEMORIA_MAXIMA SCRIPT_RESPALDO HORARIO "
  for f in "$PLANTILLAS"/*; do
    while IFS= read -r m; do
      if [ -z "$m" ]; then continue; fi
      if [[ $conocidos != *" $m "* ]]; then
        echo "$(basename "$f") usa {{$m}}"
        return 1
      fi
    done < <(marcadores_en "$(cat "$f")")
  done
}

@test "si falta un valor, falla con código 3, dice cuál y no imprime nada" {
  run --separate-stderr rellenar_plantilla "$PLANTILLAS/nginx-app.conf" NOMBRE=demo DOMINIO=app.ejemplo.com
  [ "$status" -eq 3 ]
  [ -z "$output" ]
  [[ $stderr == *PUERTO* ]]
  [[ $stderr == *TAMANO_SUBIDA* ]]
  [[ $stderr == *CACHE_ESTATICOS* ]]
}

@test "reemplaza todas las apariciones y respeta caracteres especiales" {
  printf '{{A}} y {{A}}\nvalor={{B}}\n' > "$BATS_TEST_TMPDIR/p.txt"
  run rellenar_plantilla "$BATS_TEST_TMPDIR/p.txt" A=uno 'B=a&b/c\d $HOME *'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "uno y uno" ]
  [ "${lines[1]}" = 'valor=a&b/c\d $HOME *' ]
}

@test "conserva el salto de línea final" {
  printf 'hola {{A}}\n' > "$BATS_TEST_TMPDIR/p.txt"
  rellenar_plantilla "$BATS_TEST_TMPDIR/p.txt" A=mundo > "$BATS_TEST_TMPDIR/salida.txt"
  printf 'hola mundo\n' | cmp - "$BATS_TEST_TMPDIR/salida.txt"
}

@test "un valor no puede meter un marcador nuevo que quede sin rellenar" {
  printf '{{A}}\n' > "$BATS_TEST_TMPDIR/p.txt"
  run rellenar_plantilla "$BATS_TEST_TMPDIR/p.txt" 'A={{B}}'
  [ "$status" -eq 3 ]
}

@test "pares mal escritos y plantillas que no existen" {
  run rellenar_plantilla "$PLANTILLAS/nginx-acme.conf" DOMINIO
  [ "$status" -eq 2 ]
  run rellenar_plantilla "$PLANTILLAS/nginx-acme.conf" dominio=x
  [ "$status" -eq 2 ]
  run rellenar_plantilla "$PLANTILLAS/no-existe.conf" A=b
  [ "$status" -eq 1 ]
}
