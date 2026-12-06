#!/usr/bin/env bats
# Rotación de respaldos: 7 diarios y 4 semanales.

setup() {
  load ayudante
  cargar_libs
}

# respaldos_hasta <AAAA-MM-DD> <días>: un respaldo a las 03:15 de cada día,
# terminando en la fecha dada.
respaldos_hasta() {
  local fin=$1 dias=$2 i
  for (( i = 0; i < dias; i++ )); do
    printf 'app_%s-031500.dump\n' "$(date -u -d "$fin - $i days" +%Y%m%d)"
  done
}

# conservados <diarios> <semanales> <archivo ...>: los que no se borran, ordenados.
conservados() {
  local diarios=$1 semanales=$2
  shift 2
  local borrar
  borrar=$(respaldos_a_borrar "$diarios" "$semanales" "$@")
  printf '%s\n' "$@" | grep -vxF -f <(printf '%s\n' "$borrar") | sort
}

@test "con siete días o menos no se borra nada" {
  mapfile -t archivos < <(respaldos_hasta 2026-11-29 7)
  run respaldos_a_borrar 7 4 "${archivos[@]}"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "60 días que terminan en domingo: quedan 7 diarios y 3 domingos anteriores" {
  # 2026-11-29 es domingo. Los 7 diarios son del 23 al 29 (semana 48); los
  # semanales suman el último respaldo de las semanas 47, 46 y 45.
  mapfile -t archivos < <(respaldos_hasta 2026-11-29 60)
  run conservados 7 4 "${archivos[@]}"
  [ "$status" -eq 0 ]
  esperado=$(printf 'app_%s-031500.dump\n' 20261108 20261115 20261122 \
    20261123 20261124 20261125 20261126 20261127 20261128 20261129)
  [ "$output" = "$esperado" ]
}

@test "30 días que terminan en miércoles: los semanales se cruzan con los diarios" {
  # Diarios: del 26-nov al 2-dic. Semana 49 y 48 ya están cubiertas por los
  # diarios (2-dic y 29-nov); se suman el 22 y el 15 de noviembre.
  mapfile -t archivos < <(respaldos_hasta 2026-12-02 30)
  run conservados 7 4 "${archivos[@]}"
  esperado=$(printf 'app_%s-031500.dump\n' 20261115 20261122 \
    20261126 20261127 20261128 20261129 20261130 20261201 20261202)
  [ "$output" = "$esperado" ]
}

@test "dos respaldos el mismo día: se queda el más reciente" {
  run respaldos_a_borrar 7 4 app_20261129-031500.dump app_20261129-140000.dump app_20261128-031500.dump
  [ "$status" -eq 0 ]
  [ "$output" = "app_20261129-031500.dump" ]
}

@test "si faltan días, los diarios cuentan días con respaldo, no días de calendario" {
  # Un respaldo cada tres días: se conservan los siete más recientes.
  archivos=()
  for i in $(seq 0 3 30); do
    archivos+=("app_$(date -u -d "2026-11-30 - $i days" +%Y%m%d)-031500.dump")
  done
  run conservados 7 0 "${archivos[@]}"
  [ "$(wc -l <<<"$output")" -eq 7 ]
  [[ $output == *app_20261130-031500.dump* ]]
  [[ $output == *app_20261112-031500.dump* ]]
  [[ $output != *app_20261109-031500.dump* ]]
}

@test "funciona igual con los globales .sql.gz y con rutas completas" {
  run respaldos_a_borrar 1 0 /var/backups/postgres/globales/globales_20261129-031500.sql.gz \
    /var/backups/postgres/globales/globales_20261128-031500.sql.gz
  [ "$output" = "/var/backups/postgres/globales/globales_20261128-031500.sql.gz" ]
}

@test "no toca archivos con otro nombre" {
  run respaldos_a_borrar 1 0 app_20261129-031500.dump app_20261128-031500.dump \
    notas.txt app_20261101.dump app_20261101-031500.dump.parcial copia-manual.dump
  [ "$output" = "app_20261128-031500.dump" ]
}

@test "sin archivos no imprime nada" {
  run respaldos_a_borrar 7 4
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "fecha y base salen del nombre del archivo" {
  [ "$(fecha_de_respaldo teleconsulta_20261129-031500.dump)" = 20261129031500 ]
  [ "$(base_desde_respaldo teleconsulta_20261129-031500.dump)" = teleconsulta ]
  [ "$(base_desde_respaldo /var/backups/postgres/mi_app/mi_app_20261129-031500.dump)" = mi_app ]
  [ "$(base_desde_respaldo globales_20261129-031500.sql.gz)" = globales ]
  run base_desde_respaldo respaldo.dump
  [ "$status" -eq 1 ]
  run fecha_de_respaldo app_2026-11-29.dump
  [ "$status" -eq 1 ]
}

@test "también reconoce los .tar.gz de respaldo-archivos.sh" {
  [ "$(fecha_de_respaldo contesta_20261206-034500.tar.gz)" = 20261206034500 ]
  [ "$(base_desde_respaldo /var/backups/archivos/contesta/contesta_20261206-034500.tar.gz)" = contesta ]
  run respaldos_a_borrar 1 0 mostrador_20261206-034500.tar.gz mostrador_20261205-034500.tar.gz \
    mostrador_20261204-034500.tar.gz.parcial
  [ "$output" = "mostrador_20261205-034500.tar.gz" ]
}

@test "semana ISO" {
  [ "$(semana_iso 20261129)" = 2026-48 ]
  [ "$(semana_iso 20261130)" = 2026-49 ]
  # El 1 de enero de 2027 cae viernes y es de la semana 53 de 2026.
  [ "$(semana_iso 20270101)" = 2026-53 ]
}
