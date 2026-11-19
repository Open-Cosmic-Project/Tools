#!/usr/bin/env bash
#
# build_csh.sh — Cross-compila CSH (fork de ZSH) para CosmicOS
#
# Uso: build_csh.sh <arch> <product> <channel> <root_dir> <out_bin>
#
# Genera un binario de CSH para la arquitectura objetivo,
# enlazando ncurses estática del sysroot del toolchain.
#

set -euo pipefail

ARCH="${1:?Falta arquitectura (arm64|riscv64|x86_64)}"
PRODUCT="${2:?Falta producto}"
CHANNEL="${3:?Falta canal}"
ROOT_DIR="${4:?Falta directorio raíz}"
OUT_BIN="${5:?Falta ruta de salida del binario}"

CSH_SRC="$ROOT_DIR/core/csh"
SYSROOT="$ROOT_DIR/toolchain/sysroot-${ARCH}"

# Configuración del cross-compiler
CC=""
HOST_TRIPLE=""
case "$ARCH" in
    arm64)
        CC="aarch64-linux-gnu-gcc"
        HOST_TRIPLE="aarch64-linux-gnu"
        ;;
    riscv64)
        CC="riscv64-linux-gnu-gcc"
        HOST_TRIPLE="riscv64-linux-gnu"
        ;;
    x86_64)
        CC="gcc"
        HOST_TRIPLE=""
        ;;
    *)
        echo "[CSH] Error: arquitectura '$ARCH' no soportada" >&2
        exit 1
        ;;
esac

# Verificar que el sysroot de ncurses existe
if [ ! -d "$SYSROOT/include" ] || [ ! -d "$SYSROOT/lib" ]; then
    echo "[CSH] Error: sysroot de ncurses no encontrado en $SYSROOT" >&2
    echo "[CSH] Ejecuta primero: tools/cosmic-build/ninja/build_ncurses.sh $ARCH" >&2
    exit 1
fi

cd "$CSH_SRC"

# Limpiar build anterior si existe
if [ -f Makefile ]; then
    make distclean 2>/dev/null || true
fi

echo "[CSH] Configurando CSH para $ARCH ($HOST_TRIPLE)..."

# Configure con cross-compilation
CONFIGURE_ARGS=(
    --prefix=/usr
    --disable-dynamic
    --disable-gdbm
    --disable-pcre
    --enable-cap=no
    --with-tcsetpgrp
    --enable-multibyte
    --enable-unicode9
    --enable-function-subdirs
    --enable-zsh-secure-free
    --with-term-lib="ncursesw tinfow"
    CPPFLAGS="-I$SYSROOT/include -I$SYSROOT/include/ncursesw -DCOSMICOS_PRODUCT=\"$PRODUCT\" -DPRODUCT_$PRODUCT -DCOSMICOS_TARGET=\"$ARCH\" -DCOSMICOS_CHANNEL=\"$CHANNEL\""
    LDFLAGS="-L$SYSROOT/lib"
    LIBS="-lncursesw -ltinfow"
)

if [ -n "$HOST_TRIPLE" ]; then
    CONFIGURE_ARGS+=(
        "--host=$HOST_TRIPLE"
        "CC=$CC"
    )
fi

./configure "${CONFIGURE_ARGS[@]}" 2>&1 | while IFS= read -r line; do
    echo "[CSH/configure] $line"
done

CONFIG_EXIT=${PIPESTATUS[0]}
if [ "$CONFIG_EXIT" -ne 0 ]; then
    echo "[CSH] Error: configure falló con código $CONFIG_EXIT" >&2
    exit 1
fi

echo "[CSH] Compilando CSH..."
make -j"$(nproc)" 2>&1 | while IFS= read -r line; do
    echo "[CSH/make] $line"
done

MAKE_EXIT=${PIPESTATUS[0]}
if [ "$MAKE_EXIT" -ne 0 ]; then
    echo "[CSH] Error: make falló con código $MAKE_EXIT" >&2
    exit 1
fi

# Copiar binario al directorio de salida
if [ -f "Src/zsh" ]; then
    cp "Src/zsh" "$OUT_BIN"
    echo "[CSH] ✓ Binario CSH instalado en $OUT_BIN"
    file "$OUT_BIN"
else
    echo "[CSH] Error: no se encontró el binario Src/zsh después de la compilación" >&2
    exit 1
fi
