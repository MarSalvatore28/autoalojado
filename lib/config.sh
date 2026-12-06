#!/usr/bin/env bash
# Lectura y escritura de archivos clave=valor (app.conf, .env, autoalojado.conf).
# No ejecuta el contenido de los archivos: los lee línea por línea.
# Se carga con source desde lib/comun.sh o desde las pruebas.

# Quita espacios al inicio y al final, y un par de comillas que envuelvan el valor.
quitar_comillas() {
  local v=${1-}
  v=${v#"${v%%[![:space:]]*}"}
  v=${v%"${v##*[![:space:]]}"}
  if (( ${#v} >= 2 )); then
    if [[ $v == \"*\" || $v == \'*\' ]]; then
      v=${v:1:${#v}-2}
    fi
  fi
  printf '%s\n' "$v"
}

# leer_valor <archivo> <clave>
# Imprime el valor de la clave. Si aparece varias veces, gana la última.
# Devuelve 1 si el archivo no existe o la clave no está.
leer_valor() {
  local archivo=$1 clave=$2 linea valor="" encontrado=0
  [[ -r $archivo ]] || return 1
  while IFS= read -r linea || [[ -n $linea ]]; do
    linea=${linea%$'\r'}
    if [[ $linea =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*=(.*)$ ]]; then
      if [[ ${BASH_REMATCH[2]} == "$clave" ]]; then
        valor=${BASH_REMATCH[3]}
        encontrado=1
      fi
    fi
  done < "$archivo"
  if (( ! encontrado )); then
    return 1
  fi
  quitar_comillas "$valor"
}

# texto_con_valor <clave> <valor>
# Lee un archivo .env por la entrada estándar y lo imprime con la clave puesta:
# reemplaza la primera línea de esa clave, borra las repetidas y, si no estaba,
# la agrega al final. El resto de líneas y comentarios quedan igual.
texto_con_valor() {
  local clave=$1 valor=$2 linea puesto=0
  while IFS= read -r linea || [[ -n $linea ]]; do
    if [[ $linea =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*= ]] \
      && [[ ${BASH_REMATCH[2]} == "$clave" ]]; then
      if (( ! puesto )); then
        printf '%s=%s\n' "$clave" "$valor"
        puesto=1
      fi
    else
      printf '%s\n' "$linea"
    fi
  done
  if (( ! puesto )); then
    printf '%s=%s\n' "$clave" "$valor"
  fi
}

# buscar_app_por_valor <raiz_apps> <clave> <valor> [app_a_excluir]
# Revisa el app.conf de cada app y muestra la primera que tenga clave=valor.
# Devuelve 1 si ninguna lo tiene.
buscar_app_por_valor() {
  local raiz=$1 clave=$2 valor=$3 excluir=${4-} conf app actual
  for conf in "$raiz"/*/app.conf; do
    [[ -f $conf ]] || continue
    app=$(basename "$(dirname "$conf")")
    if [[ $app == "$excluir" ]]; then
      continue
    fi
    actual=$(leer_valor "$conf" "$clave") || continue
    if [[ $actual == "$valor" ]]; then
      printf '%s\n' "$app"
      return 0
    fi
  done
  return 1
}
