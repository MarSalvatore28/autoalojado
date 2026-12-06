#!/usr/bin/env bash
# Qué releases y qué respaldos borrar. Solo decide: no toca archivos.
# Se carga con source desde lib/comun.sh o desde las pruebas.

# Los releases se llaman con la fecha y hora UTC del despliegue: AAAAMMDDHHMMSS.
es_release() {
  [[ ${1-} =~ ^[0-9]{14}$ ]]
}

# releases_a_borrar <conservar> <actual> [release ...]
# Imprime, del más viejo al más nuevo, los releases que sobran: todos menos los
# <conservar> más nuevos y menos el actual, aunque el actual sea más viejo.
# Ignora nombres que no tengan forma de release.
releases_a_borrar() {
  local conservar=$1 actual=$2 r i=0
  shift 2
  local -a validos=() ordenados=() sobran=()
  for r in "$@"; do
    if es_release "$r"; then
      validos+=("$r")
    fi
  done
  if (( ${#validos[@]} == 0 )); then
    return 0
  fi
  mapfile -t ordenados < <(printf '%s\n' "${validos[@]}" | sort -ru)
  for r in "${ordenados[@]}"; do
    i=$((i + 1))
    if (( i <= conservar )) || [[ $r == "$actual" ]]; then
      continue
    fi
    sobran+=("$r")
  done
  if (( ${#sobran[@]} > 0 )); then
    printf '%s\n' "${sobran[@]}" | sort
  fi
}

# release_anterior <actual> [release ...]
# Imprime el release más nuevo que sea anterior al actual. Devuelve 1 si no hay.
release_anterior() {
  local actual=$1 r mejor=""
  shift
  for r in "$@"; do
    if es_release "$r" && [[ $r < "$actual" ]] && [[ -z $mejor || $r > "$mejor" ]]; then
      mejor=$r
    fi
  done
  if [[ -z $mejor ]]; then
    return 1
  fi
  printf '%s\n' "$mejor"
}

# Los respaldos se llaman <base>_AAAAMMDD-HHMMSS.dump (o .sql.gz para los globales
# de Postgres y .tar.gz para los archivos de una app).
fecha_de_respaldo() {
  local nombre
  nombre=$(basename "${1-}")
  if [[ $nombre =~ _([0-9]{8})-([0-9]{6})\.(dump|sql\.gz|tar\.gz)$ ]]; then
    printf '%s%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
    return 0
  fi
  return 1
}

# base_desde_respaldo <archivo>: el nombre de la base (o de la app) según el nombre del archivo.
base_desde_respaldo() {
  local nombre
  nombre=$(basename "${1-}")
  if [[ $nombre =~ ^(.+)_[0-9]{8}-[0-9]{6}\.(dump|sql\.gz|tar\.gz)$ ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
    return 0
  fi
  return 1
}

# semana_iso <AAAAMMDD>: año y semana ISO, por ejemplo 2026-49.
semana_iso() {
  date -u -d "$1" +%G-%V
}

# respaldos_a_borrar <diarios> <semanales> [archivo ...]
# Recibe los respaldos de una misma base e imprime los que se pueden borrar.
# Se conserva el más reciente de cada uno de los últimos <diarios> días con
# respaldo y el más reciente de cada una de las últimas <semanales> semanas.
# Un mismo archivo puede contar como diario y como semanal.
# Los archivos con otro nombre no se tocan.
respaldos_a_borrar() {
  local diarios=$1 semanales=$2 a fecha dia semana conservar
  shift 2
  local -A dias_vistos=() semanas_vistas=()
  local n_dias=0 n_semanas=0
  local -a lineas=()
  for a in "$@"; do
    if fecha=$(fecha_de_respaldo "$a"); then
      lineas+=("$fecha"$'\t'"$a")
    fi
  done
  if (( ${#lineas[@]} == 0 )); then
    return 0
  fi
  while IFS=$'\t' read -r fecha a; do
    dia=${fecha:0:8}
    semana=$(semana_iso "$dia")
    conservar=0
    if [[ -z ${dias_vistos[$dia]+x} ]] && (( n_dias < diarios )); then
      dias_vistos[$dia]=1
      n_dias=$((n_dias + 1))
      conservar=1
    fi
    if [[ -z ${semanas_vistas[$semana]+x} ]] && (( n_semanas < semanales )); then
      semanas_vistas[$semana]=1
      n_semanas=$((n_semanas + 1))
      conservar=1
    fi
    if (( ! conservar )); then
      printf '%s\n' "$a"
    fi
  done < <(printf '%s\n' "${lineas[@]}" | sort -r)
}
