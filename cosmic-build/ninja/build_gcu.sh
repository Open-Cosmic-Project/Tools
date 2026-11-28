#!/usr/bin/env bash
# build_gcu.sh — Construcción de GNU CoreUtils para CosmicOS
set -euo pipefail

# Argumentos
ARCH="$1"
PRODUCT="$2"
CHANNEL="$3"
ROOT_DIR="$4"
OUT_DIR="$5"

# Configuración de variables basada en arquitectura
if [ "$ARCH" = "arm64" ]; then
    CROSS_PREFIX="aarch64-linux-gnu-"
    # Estas banderas se pueden ajustar según la necesidad
    # Usamos las definidas en build.mk para consistencia
    CFLAGS=$(grep "CFLAGS=" "$ROOT_DIR/core/gcu-fc/build.mk" | cut -d'=' -f2- | tr -d '"')
    LDFLAGS=$(grep "LDFLAGS=" "$ROOT_DIR/core/gcu-fc/build.mk" | cut -d'=' -f2- | tr -d '"')
elif [ "$ARCH" = "riscv64" ]; then
    CROSS_PREFIX="riscv64-linux-gnu-"
    CFLAGS=$(grep "CFLAGS=" "$ROOT_DIR/core/gcu-fc/build.mk" | cut -d'=' -f2- | tr -d '"')
    LDFLAGS=$(grep "LDFLAGS=" "$ROOT_DIR/core/gcu-fc/build.mk" | cut -d'=' -f2- | tr -d '"')
else
    CROSS_PREFIX=""
    CFLAGS=$(grep "CFLAGS=" "$ROOT_DIR/core/gcu-fc/build.mk" | cut -d'=' -f2- | tr -d '"')
    LDFLAGS=$(grep "LDFLAGS=" "$ROOT_DIR/core/gcu-fc/build.mk" | cut -d'=' -f2- | tr -d '"')
fi

# Directorios de trabajo
SRC_DIR="$ROOT_DIR/core/gcu-fc"
BUILD_DIR="$OUT_DIR/gcu-build"
mkdir -p "$BUILD_DIR"

# Configuración de GNU CoreUtils
# Usamos --disable-debug, --disable-doc para una build ligera
# --enable-installlocal permite instalar en el directorio de salida de Ninja
configure_args="--prefix=$OUT_DIR \
                 --disable-debug \
                 --disable-doc \
                 --enable-installlocal \
                 --with-sysroot=/ \
                 --disable-werror"

# Ejecución de configure
echo "Configurando GNU CoreUtils para $ARCH..."
$CROSS_PREFIX./configure $configure_args \
    CFLAGS="$CFLAGS" \
    LDFLAGS="$LDFLAGS" \
    --build=$BUILD_DIR

# Construcción
echo "Compilando GNU CoreUtils..."
cd "$BUILD_DIR"
make -j$(nproc)
make install

echo "Instalación completada en $OUT_DIR"
