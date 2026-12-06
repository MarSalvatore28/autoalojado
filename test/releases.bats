#!/usr/bin/env bats
# Qué releases se borran y a cuál se vuelve.

setup() {
  load ayudante
  cargar_libs
}

# Siete releases, del más viejo al más nuevo.
R1=20261101090000
R2=20261102090000
R3=20261103090000
R4=20261104090000
R5=20261105090000
R6=20261106090000
R7=20261107090000

@test "sin releases no hay nada que borrar" {
  run releases_a_borrar 5 ""
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "con cinco o menos no se borra ninguno" {
  run releases_a_borrar 5 "$R5" "$R1" "$R2" "$R3" "$R4" "$R5"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "con siete conserva los cinco más nuevos y borra los dos más viejos" {
  run releases_a_borrar 5 "$R7" "$R1" "$R2" "$R3" "$R4" "$R5" "$R6" "$R7"
  [ "$status" -eq 0 ]
  [ "$output" = "$R1"$'\n'"$R2" ]
}

@test "el orden en que llegan no importa" {
  run releases_a_borrar 5 "$R7" "$R4" "$R7" "$R1" "$R6" "$R2" "$R5" "$R3"
  [ "$output" = "$R1"$'\n'"$R2" ]
}

@test "nunca borra el current aunque sea de los más viejos" {
  # Después de revertir varias veces, current puede quedar atrás.
  run releases_a_borrar 5 "$R1" "$R1" "$R2" "$R3" "$R4" "$R5" "$R6" "$R7"
  [ "$status" -eq 0 ]
  [ "$output" = "$R2" ]
  [[ $output != *"$R1"* ]]
}

@test "nunca borra el current aunque se pida conservar uno solo" {
  run releases_a_borrar 1 "$R3" "$R1" "$R2" "$R3" "$R4"
  [ "$output" = "$R1"$'\n'"$R2" ]
}

@test "ignora lo que no tiene forma de release" {
  run releases_a_borrar 2 "$R4" "$R1" tmp 2026 "${R2}-roto" "$R3" "$R4" ".current-nuevo"
  [ "$status" -eq 0 ]
  [ "$output" = "$R1" ]
}

@test "un nombre repetido cuenta una sola vez" {
  run releases_a_borrar 2 "$R3" "$R1" "$R1" "$R2" "$R3"
  [ "$output" = "$R1" ]
}

@test "release_anterior da el más nuevo de los anteriores al actual" {
  run release_anterior "$R5" "$R1" "$R2" "$R3" "$R4" "$R5" "$R6" "$R7"
  [ "$status" -eq 0 ]
  [ "$output" = "$R4" ]
  run release_anterior "$R7" "$R7" "$R3" "$R6"
  [ "$output" = "$R6" ]
}

@test "release_anterior falla si el actual es el más viejo o no hay otros" {
  run release_anterior "$R1" "$R1" "$R2" "$R3"
  [ "$status" -eq 1 ]
  run release_anterior "$R1" "$R1"
  [ "$status" -eq 1 ]
  run release_anterior "" "$R1" "$R2"
  [ "$status" -eq 1 ]
}

@test "es_release solo acepta la marca de tiempo de 14 dígitos" {
  es_release 20261206153000
  run ! es_release 2026120615300
  run ! es_release 202612061530000
  run ! es_release 2026-12-06
  run ! es_release ""
}
