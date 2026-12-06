#!/usr/bin/env bats
# --ayuda y opciones desconocidas en todos los scripts.

setup() {
  load ayudante
  preparar_raiz_falsa
}

SCRIPTS=(preparar-servidor.sh nueva-app.sh desplegar.sh revertir.sh estado.sh
  postgres/crear-base.sh postgres/respaldo-postgres.sh postgres/restaurar-postgres.sh
  archivos/respaldo-archivos.sh archivos/restaurar-archivos.sh)

@test "todos los scripts responden a --ayuda con código 0" {
  for s in "${SCRIPTS[@]}"; do
    run "$RAIZ_REPO/$s" --ayuda
    if [ "$status" -ne 0 ] || [[ $output != Uso:* ]]; then
      echo "$s --ayuda: código $status"
      echo "$output"
      return 1
    fi
  done
}

@test "todos los scripts rechazan una opción desconocida con código 2" {
  for s in "${SCRIPTS[@]}"; do
    run "$RAIZ_REPO/$s" --no-existe
    if [ "$status" -ne 2 ]; then
      echo "$s --no-existe: código $status"
      echo "$output"
      return 1
    fi
  done
}

@test "todos los scripts tienen shebang de bash y set -euo pipefail" {
  for s in "${SCRIPTS[@]}"; do
    [ "$(head -n 1 "$RAIZ_REPO/$s")" = "#!/usr/bin/env bash" ]
    grep -qx 'set -euo pipefail' "$RAIZ_REPO/$s"
  done
}
