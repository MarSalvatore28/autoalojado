#!/usr/bin/env bash
# Relleno de plantillas con marcadores {{VARIABLE}}.
# Se carga con source desde lib/comun.sh o desde las pruebas.

# rellenar_plantilla <archivo> [VARIABLE=valor ...]
# Imprime la plantilla con cada {{VARIABLE}} cambiada por su valor.
# Falla si queda algún marcador sin valor, para no instalar un archivo a medias.
# Códigos: 1 no se puede leer la plantilla, 2 par mal escrito, 3 faltan valores.
rellenar_plantilla() {
  local plantilla=$1 texto par clave valor faltan
  shift
  if [[ ! -r $plantilla ]]; then
    echo "no puedo leer la plantilla $plantilla" >&2
    return 1
  fi
  texto=$(cat "$plantilla"; printf .)
  texto=${texto%.}
  for par in "$@"; do
    if [[ $par != *=* ]]; then
      echo "valor mal escrito: \"$par\" (se espera VARIABLE=valor)" >&2
      return 2
    fi
    clave=${par%%=*}
    valor=${par#*=}
    if [[ ! $clave =~ ^[A-Z][A-Z0-9_]*$ ]]; then
      echo "nombre de variable no válido: \"$clave\"" >&2
      return 2
    fi
    # Las comillas en el reemplazo evitan que bash 5.2 trate & como el texto encontrado.
    texto=${texto//"{{$clave}}"/"$valor"}
  done
  faltan=$(marcadores_en "$texto")
  if [[ -n $faltan ]]; then
    echo "faltan valores en $(basename "$plantilla"): $(tr '\n' ' ' <<<"$faltan")" >&2
    return 3
  fi
  printf '%s' "$texto"
}

# marcadores_en <texto>
# Lista, sin repetir, los nombres de los {{MARCADORES}} que aparecen en el texto.
marcadores_en() {
  grep -oE '\{\{[A-Za-z0-9_]+\}\}' <<<"$1" | sed -E 's/^\{\{(.*)\}\}$/\1/' | sort -u || true
}
