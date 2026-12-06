#!/usr/bin/env bats
# desplegar.sh y revertir.sh sobre un servidor de mentira (git, npm, pm2 y curl falsos).

setup() {
  load ayudante
  preparar_raiz_falsa
  requerir_enlaces
  crear_app_falsa demo 3001
  APP="$AUTOALOJADO_RAIZ/srv/apps/demo"
  REPO=https://github.com/MarSalvatore28/teleconsulta.git
}

actual() {
  basename "$(readlink "$APP/current")"
}

cuantos_releases() {
  find "$APP/releases" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' '
}

poner_en_app_conf() {
  local clave=$1 valor=$2
  grep -v "^$clave=" "$APP/app.conf" > "$APP/app.conf.tmp"
  printf '%s="%s"\n' "$clave" "$valor" >> "$APP/app.conf.tmp"
  mv "$APP/app.conf.tmp" "$APP/app.conf"
}

@test "primer despliegue: release nuevo, current, compartidos y pm2" {
  run "$RAIZ_REPO/desplegar.sh" demo "$REPO" main
  echo "$output"
  [ "$status" -eq 0 ]
  [ -L "$APP/current" ]
  rel=$(actual)
  [[ $rel =~ ^[0-9]{14}$ ]]
  [ "$(readlink "$APP/releases/$rel/.env")" = ../../shared/.env ]
  [ "$(readlink "$APP/releases/$rel/uploads")" = ../../shared/uploads ]
  [ -d "$APP/shared/uploads" ]
  [ ! -e "$APP/releases/$rel/.git" ]
  [ "$(cat "$APP/releases/$rel/REVISION")" = abc1234 ]
  grep -q "^git clone --quiet --depth 1 --single-branch --branch main $REPO " "$LLAMADAS"
  grep -q '^npm ci --omit=dev' "$LLAMADAS"
  grep -q "^pm2 startOrReload $APP/ecosystem.config.cjs --update-env" "$LLAMADAS"
  grep -q '^pm2 save' "$LLAMADAS"
  grep -qx "REPO=$REPO" "$APP/ultimo-despliegue"
  grep -q "desplegado $rel" "$APP/despliegues.log"
}

@test "sin repo ni rama usa los del último despliegue" {
  run "$RAIZ_REPO/desplegar.sh" demo "$REPO" develop
  [ "$status" -eq 0 ]
  run "$RAIZ_REPO/desplegar.sh" demo
  [ "$status" -eq 0 ]
  [ "$(grep -c "^git clone .*--branch develop $REPO " "$LLAMADAS")" -eq 2 ]
}

@test "el primer despliegue sin repo es un error de uso" {
  run "$RAIZ_REPO/desplegar.sh" demo
  [ "$status" -eq 2 ]
  [[ $output == *"falta el repositorio"* ]]
}

@test "guarda solo los 5 releases más nuevos" {
  for i in 1 2 3 4 5 6 7; do
    run "$RAIZ_REPO/desplegar.sh" demo "$REPO"
    [ "$status" -eq 0 ]
  done
  [ "$(cuantos_releases)" -eq 5 ]
  mas_nuevo=$(find "$APP/releases" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort | tail -n 1)
  [ "$(actual)" = "$mas_nuevo" ]
}

@test "si la salud falla, vuelve solo al release anterior y termina con 3" {
  run "$RAIZ_REPO/desplegar.sh" demo "$REPO"
  [ "$status" -eq 0 ]
  primero=$(actual)
  touch "$BATS_TEST_TMPDIR/salud-falla"
  run "$RAIZ_REPO/desplegar.sh" demo "$REPO"
  echo "$output"
  [ "$status" -eq 3 ]
  [ "$(actual)" = "$primero" ]
  [ "$(cuantos_releases)" -eq 1 ]
  [[ $output == *"Volviendo a $primero"* ]]
  [ "$(grep -c '^pm2 startOrReload' "$LLAMADAS")" -eq 3 ]
  grep -q "se volvió a $primero" "$APP/despliegues.log"
}

@test "si pm2 dice que la app no está online, también vuelve" {
  run "$RAIZ_REPO/desplegar.sh" demo "$REPO"
  [ "$status" -eq 0 ]
  primero=$(actual)
  crear_stub pm2 '
if [[ $1 == jlist ]]; then
  echo "[{\"name\":\"demo\",\"pm2_env\":{\"status\":\"errored\",\"restart_time\":15},\"monit\":{\"memory\":0}}]"
fi'
  run "$RAIZ_REPO/desplegar.sh" demo "$REPO"
  [ "$status" -eq 3 ]
  [ "$(actual)" = "$primero" ]
}

@test "si la salud falla en el primer despliegue, avisa que no hay a dónde volver" {
  touch "$BATS_TEST_TMPDIR/salud-falla"
  run "$RAIZ_REPO/desplegar.sh" demo "$REPO"
  [ "$status" -eq 3 ]
  [[ $output == *"no hay release anterior"* ]]
}

@test "si las migraciones fallan, el release no se activa y se borra" {
  run "$RAIZ_REPO/desplegar.sh" demo "$REPO"
  [ "$status" -eq 0 ]
  primero=$(actual)
  poner_en_app_conf COMANDO_MIGRAR "exit 1"
  run "$RAIZ_REPO/desplegar.sh" demo "$REPO"
  [ "$status" -eq 1 ]
  [[ $output == *"migraciones fallaron"* ]]
  [ "$(actual)" = "$primero" ]
  [ "$(cuantos_releases)" -eq 1 ]
}

@test "las migraciones corren dentro del release con las variables de shared/.env" {
  poner_en_app_conf COMANDO_MIGRAR "printenv SECRETO > $BATS_TEST_TMPDIR/migracion.txt; pwd >> $BATS_TEST_TMPDIR/migracion.txt"
  run "$RAIZ_REPO/desplegar.sh" demo "$REPO"
  [ "$status" -eq 0 ]
  [ "$(sed -n 1p "$BATS_TEST_TMPDIR/migracion.txt")" = x ]
  [[ $(sed -n 2p "$BATS_TEST_TMPDIR/migracion.txt") == */releases/$(actual) ]]
}

@test "con comando de compilación instala todo, compila y quita lo de desarrollo" {
  poner_en_app_conf COMANDO_COMPILAR "npm run build"
  run "$RAIZ_REPO/desplegar.sh" demo "$REPO"
  [ "$status" -eq 0 ]
  grep -q '^npm ci --include=dev' "$LLAMADAS"
  grep -q '^npm run build' "$LLAMADAS"
  grep -q '^npm prune --omit=dev' "$LLAMADAS"
}

@test "sin package-lock.json no despliega y no deja restos" {
  crear_stub git '
if [[ $1 == clone ]]; then mkdir -p "${@: -1}"; echo "{}" > "${@: -1}/package.json"; fi
if [[ $1 == -C ]]; then echo abc1234; fi'
  run "$RAIZ_REPO/desplegar.sh" demo "$REPO"
  [ "$status" -eq 1 ]
  [[ $output == *"package-lock.json"* ]]
  [ ! -e "$APP/current" ]
  [ "$(cuantos_releases)" -eq 0 ]
}

@test "datos no válidos terminan con código 2" {
  run "$RAIZ_REPO/desplegar.sh" Demo "$REPO"
  [ "$status" -eq 2 ]
  run "$RAIZ_REPO/desplegar.sh" demo "repo sin esquema"
  [ "$status" -eq 2 ]
  run "$RAIZ_REPO/desplegar.sh" demo "$REPO" "rama;mala"
  [ "$status" -eq 2 ]
  run "$RAIZ_REPO/desplegar.sh" noexiste "$REPO"
  [ "$status" -eq 2 ]
}

@test "revertir vuelve al anterior, se puede elegir release y avisa cuando no hay más" {
  run "$RAIZ_REPO/desplegar.sh" demo "$REPO"
  primero=$(actual)
  run "$RAIZ_REPO/desplegar.sh" demo "$REPO"
  segundo=$(actual)
  [ "$primero" != "$segundo" ]

  run "$RAIZ_REPO/revertir.sh" demo
  [ "$status" -eq 0 ]
  [ "$(actual)" = "$primero" ]
  # revertir no borra nada
  [ "$(cuantos_releases)" -eq 2 ]

  run "$RAIZ_REPO/revertir.sh" demo
  [ "$status" -eq 1 ]
  [[ $output == *"no hay un release anterior"* ]]

  run "$RAIZ_REPO/revertir.sh" demo "$segundo"
  [ "$status" -eq 0 ]
  [ "$(actual)" = "$segundo" ]

  run "$RAIZ_REPO/revertir.sh" demo 20200101000000
  [ "$status" -eq 2 ]

  run "$RAIZ_REPO/revertir.sh" --lista demo
  [ "$status" -eq 0 ]
  [[ $output == *"* $segundo"*"(activo)"* ]]
}

@test "revertir sin ningún release activo es un error" {
  run "$RAIZ_REPO/revertir.sh" demo
  [ "$status" -eq 1 ]
}
