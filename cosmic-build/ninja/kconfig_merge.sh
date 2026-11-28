#!/usr/bin/env bash
#
# kconfig_merge.sh — defconfig del producto + fragmento del dispositivo
#
# Uso: kconfig_merge.sh <kernel_arch> <cross_prefix> <kernel_dir> <defconfig> <fragmento>
#
# Falla con un mensaje claro si falta el defconfig o el fragmento, y comprueba
# que cada opción del fragmento sobrevivió a `make olddefconfig` (si una opción
# pierde sus dependencias, Kconfig la descarta en silencio).
#
set -euo pipefail

KARCH="$1"
CROSS="$2"
KDIR="$3"
DEFCONFIG="$4"
FRAGMENT="$5"

[ -f "$DEFCONFIG" ] || { echo "[KCONFIG] No existe el defconfig: $DEFCONFIG" >&2; exit 1; }
[ -f "$FRAGMENT" ]  || { echo "[KCONFIG] No existe el fragmento del dispositivo: $FRAGMENT" >&2; exit 1; }

cp "$DEFCONFIG" "$KDIR/.config"
cd "$KDIR"
ARCH="$KARCH" CROSS_COMPILE="$CROSS" scripts/kconfig/merge_config.sh -m .config "$FRAGMENT" >/dev/null
make ARCH="$KARCH" CROSS_COMPILE="$CROSS" HOSTCC=gcc olddefconfig >/dev/null

missing=0
while IFS= read -r line; do
    case "$line" in ''|'#'*) continue ;; esac
    if ! grep -qxF "$line" .config; then
        echo "[KCONFIG] Falta en el .config final: $line" >&2
        missing=1
    fi
done < "$FRAGMENT"
[ "$missing" -eq 0 ] || exit 1

echo "[KCONFIG] OK: $(grep -cvE '^(#|$)' "$FRAGMENT") opciones de $(basename "$(dirname "$FRAGMENT")") aplicadas"
