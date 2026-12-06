#!/usr/bin/env bash
# Validación de los datos que llegan por la línea de comandos.
# Cada función devuelve 0 si el valor sirve, o 1 y explica el problema por stderr.
# Se carga con source desde lib/comun.sh o desde las pruebas.

# Nombre de app: de 2 a 32 caracteres, minúsculas, números y guiones.
# Se usa en rutas, en pm2, en nginx y como base de datos, por eso es estricto.
validar_nombre_app() {
  local n=${1-}
  if [[ -z $n ]]; then
    echo "falta el nombre de la app" >&2
    return 1
  fi
  if (( ${#n} > 32 )) || [[ ! $n =~ ^[a-z][a-z0-9-]*[a-z0-9]$ ]]; then
    echo "nombre no válido: \"$n\". Usa de 2 a 32 caracteres en minúsculas, números o guiones; que empiece con letra y no termine en guion" >&2
    return 1
  fi
}

# Dominio completo, en minúsculas, sin esquema ni barra final. No acepta IPs ni comodines.
validar_dominio() {
  local d=${1-}
  if [[ -z $d ]]; then
    echo "falta el dominio" >&2
    return 1
  fi
  if (( ${#d} > 253 )) || [[ ! $d =~ ^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$ ]]; then
    echo "dominio no válido: \"$d\". Escríbelo en minúsculas, sin http:// ni barras; por ejemplo app.ejemplo.com" >&2
    return 1
  fi
}

# Puerto donde escucha la app: de 1024 a 65535 (las apps no corren como root).
validar_puerto() {
  local p=${1-}
  if [[ ! $p =~ ^[1-9][0-9]{3,4}$ ]] || (( p < 1024 || p > 65535 )); then
    echo "puerto no válido: \"$p\". Usa un número entre 1024 y 65535" >&2
    return 1
  fi
}

# Rama de git: letras, números, punto, guion, guion bajo y barra, sin «..».
validar_rama() {
  local r=${1-}
  if [[ ! $r =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ ]] || [[ $r == *..* || $r == *//* || $r == */ || $r == *.lock ]]; then
    echo "rama no válida: \"$r\"" >&2
    return 1
  fi
}

# Repositorio: https://, ssh://, git@servidor:ruta, file:// o una ruta absoluta.
validar_repo() {
  local r=${1-}
  if [[ -z $r || $r =~ [[:space:]] ]] || [[ ! $r =~ ^(https://|ssh://|git@|file://|/) ]]; then
    echo "repositorio no válido: \"$r\". Usa una URL https://, ssh://, git@servidor:usuario/repo.git o una ruta absoluta" >&2
    return 1
  fi
}

# Ruta de la prueba de salud, por ejemplo /salud o /api/salud?completa=1
validar_ruta_salud() {
  local r=${1-} patron='^/[A-Za-z0-9._~/%?=&-]*$'
  if [[ ! $r =~ $patron ]]; then
    echo "ruta de salud no válida: \"$r\". Debe empezar con / y no llevar espacios" >&2
    return 1
  fi
}

# Tamaño máximo de subida para nginx: 10m, 512k, 1g o un número de bytes.
validar_tamano() {
  local t=${1-}
  if [[ ! $t =~ ^[1-9][0-9]*[kKmMgG]?$ ]]; then
    echo "tamaño no válido: \"$t\". Usa algo como 10m, 512k o 1g" >&2
    return 1
  fi
}

# Instancias de pm2: un número de 1 a 99, o max.
validar_instancias() {
  local i=${1-}
  if [[ $i != max && ! $i =~ ^[1-9][0-9]?$ ]]; then
    echo "instancias no válidas: \"$i\". Usa un número de 1 a 99 o max" >&2
    return 1
  fi
}

# Archivo de entrada de la app, relativo a la raíz del repositorio.
validar_script() {
  local s=${1-}
  if [[ ! $s =~ ^[A-Za-z0-9_][A-Za-z0-9._/-]*\.(js|cjs|mjs)$ ]] || [[ $s == *..* ]]; then
    echo "archivo de entrada no válido: \"$s\". Usa una ruta relativa al repo, por ejemplo index.js o src/servidor.js" >&2
    return 1
  fi
}

# Comandos opcionales (migrar, compilar): cualquier texto de una sola línea.
validar_comando() {
  local c=${1-}
  if [[ $c == *$'\n'* || $c == *$'\r'* ]]; then
    echo "el comando debe ir en una sola línea" >&2
    return 1
  fi
}

# Nombre que se usa para la base y el usuario de Postgres: los guiones pasan a guion bajo.
nombre_base_datos() {
  local n=${1-}
  printf '%s\n' "${n//-/_}"
}

# Usuario de Linux: minúsculas, números, guion y guion bajo; hasta 32 caracteres.
validar_usuario() {
  local u=${1-}
  if [[ ! $u =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; then
    echo "usuario no válido: \"$u\"" >&2
    return 1
  fi
}

# extraer_llave_ssh <línea de authorized_keys>
# Imprime la llave pública sin las opciones que algunos proveedores ponen al
# inicio (por ejemplo command="echo usa otro usuario"). Devuelve 1 si no hay llave.
extraer_llave_ssh() {
  local linea=${1-} patron='(^|[[:space:],"])((ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)[[:space:]]+[A-Za-z0-9+/]+=*([[:space:]].*)?)$'
  local vacia='^[[:space:]]*(#.*)?$'
  linea=${linea%$'\r'}
  if [[ $linea =~ $vacia ]]; then
    return 1
  fi
  if [[ $linea =~ $patron ]]; then
    printf '%s\n' "${BASH_REMATCH[2]}"
    return 0
  fi
  return 1
}

# contar_llaves <archivo authorized_keys>: cuántas líneas tienen una llave válida.
contar_llaves() {
  local archivo=$1 linea n=0
  if [[ -r $archivo ]]; then
    while IFS= read -r linea || [[ -n $linea ]]; do
      if extraer_llave_ssh "$linea" >/dev/null; then
        n=$((n + 1))
      fi
    done < "$archivo"
  fi
  printf '%s\n' "$n"
}
