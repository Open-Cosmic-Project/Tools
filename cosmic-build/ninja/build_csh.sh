#!/usr/bin/env bash
#
# build_csh.sh — Cross-compila CSH (fork de ZSH) para CosmicOS
#
# Uso: build_csh.sh <arch> <product> <channel> <root_dir> <out_bin>
#
# Genera un binario de CSH para la arquitectura objetivo,
# enlazando ncurses estática del sysroot del toolchain.
#
#
set -euo pipefail
#
ARCH="${1:?Falta arquitectura (arm64|riscv64|x86_64)}"
PRODUCT="${2:?Falta producto}"
CHANNEL="${3:?Falta canal}"
ROOT_DIR="${4:?Falta directorio raíz}"
OUT_BIN="${5:?Falta ruta de salida del binario}"
#
CSH_SRC="$ROOT_DIR/core/csh"
SYSROOT="$ROOT_DIR/toolchain/sysroot-${ARCH}"
#
# Configuración del cross-compiler
CC=""
STRIP=""
HOST_TRIPLE=""
case "$ARCH" in
    arm64)
        CC="aarch64-linux-gnu-gcc"
        STRIP="aarch64-linux-gnu-strip"
        HOST_TRIPLE="aarch64-linux-gnu"
        ;;
    riscv64)
        CC="riscv64-linux-gnu-gcc"
        STRIP="riscv64-linux-gnu-strip"
        HOST_TRIPLE="riscv64-linux-gnu"
        ;;
    x86_64)
        CC="gcc"
        STRIP="strip"
        HOST_TRIPLE=""
        ;;
    *)
        echo "[CSH] Error: arquitectura '$ARCH' no soportada" >&2
        exit 1
        ;;
esac
#
# Verificar que el sysroot de ncurses existe
if [ ! -d "$SYSROOT/usr/include" ] || [ ! -d "$SYSROOT/usr/lib" ]; then
    echo "[CSH] Error: sysroot de ncurses no encontrado en $SYSROOT" >&2
    echo "[CSH] Ejecuta primero toolchain/sysroot.sh (compila ncurses en sysroot-$ARCH/usr)" >&2
    exit 1
fi
#
cd "$CSH_SRC"
#
# Solo reconfigura si no existe Makefile o si cambió la arquitectura
NEEDS_CONFIGURE=0
if [ ! -f Makefile ]; then
    NEEDS_CONFIGURE=1
elif [ ! -f .csh_build_arch ] || [ "$(cat .csh_build_arch 2>/dev/null)" != "$ARCH" ]; then
    make distclean 2>/dev/null || true
    NEEDS_CONFIGURE=1
fi
#
if [ "$NEEDS_CONFIGURE" -eq 1 ]; then
    echo "[CSH] Configurando CSH para $ARCH ($HOST_TRIPLE)..."
#
    export CPPFLAGS="-I$SYSROOT/usr/include -I$SYSROOT/usr/include/ncursesw -DCOSMICOS_PRODUCT=\"$PRODUCT\" -DPRODUCT_$PRODUCT -DCOSMICOS_TARGET=\"$ARCH\" -DCOSMICOS_CHANNEL=\"$CHANNEL\""
    export LDFLAGS="-L$SYSROOT/usr/lib"
    export LIBS="-lncursesw -ltinfow"
#
    if [ -n "$HOST_TRIPLE" ]; then
        export CC="$CC"
        export HOST_TRIPLE="$HOST_TRIPLE"
    fi
#
    if [ ! -x ./configure ]; then
        for t in autoconf autoheader; do
            command -v "$t" >/dev/null || { echo "[CSH] Falta $t (ejecuta toolchain/prebuilds.sh --install)" >&2; exit 1; }
        done
        echo "[CSH] Generando configure (autoconf + autoheader)..."
        { autoconf && autoheader && echo > stamp-h.in; } || { echo "[CSH] Error: autoconf/autoheader falló" >&2; exit 1; }
    fi
    ./configure --prefix=/usr ${HOST_TRIPLE:+--host="$HOST_TRIPLE" --build="$(./config.guess)"} --disable-dynamic --disable-gdbm --disable-pcre --enable-cap=no --enable-multibyte --enable-unicode9 --enable-function-subdirs --enable-csh-secure-free --with-term-lib="ncursesw tinfow" 2>&1 | while IFS= read -r line; do
        echo "[CSH/configure] $line"
    done
#
    CONFIG_EXIT=${PIPESTATUS[0]}
    if [ "$CONFIG_EXIT" -ne 0 ]; then
        echo "[CSH] Error: configure falló con código $CONFIG_EXIT" >&2
        exit 1
    fi
#
    echo "$ARCH" > .csh_build_arch
else
    echo "[CSH] Reutilizando configuración existente para $ARCH"
fi
#
echo "[CSH] Compilando CSH..."
make -j"$(nproc)" 2>&1 | while IFS= read -r line; do
    echo "[CSH/make] $line"
done
#
MAKE_EXIT=${PIPESTATUS[0]}
if [ "$MAKE_EXIT" -ne 0 ]; then
    echo "[CSH] Error: make falló con código $MAKE_EXIT" >&2
    exit 1
fi
#
# Copiar y strip el binario
if [ -f "Src/zsh" ]; then
    cp "Src/zsh" "$OUT_BIN"
    $STRIP "$OUT_BIN" 2>/dev/null || true
    echo "[CSH] ✓ Binario CSH instalado en $OUT_BIN ($(du -h "$OUT_BIN" | cut -f1))"
    file "$OUT_BIN"
else
    echo "[CSH] Error: no se encontró el binario Src/zsh después de la compilación" >&2
    exit 1
fi
