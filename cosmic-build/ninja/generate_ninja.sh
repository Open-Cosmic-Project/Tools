#!/usr/bin/env bash
#
# generate_ninja.sh — Generador del grafo de compilación build.ninja para CosmicOS
#
# 100% Bash puro, sin dependencias de Python ni runtimes ajenos.
#
# Ejes independientes (cada uno es un archivo pequeño en gen/):
#   target    arm64 | riscv64 | x86_64        gen/targets/<arch>.sh       compilador cruzado, arch del kernel/Go/Rust
#   platform  qemu | device | vbox            gen/platforms/<nombre>.sh   dispositivo (fragmento de kernel) y pasos extra
#   secciones header, stage1..3, groups, prepare   gen/sections/*.sh      el texto de build.ninja por etapas
# Un modo nuevo = un archivo nuevo en targets/ o platforms/; este script no se toca.
#
# Uso:  generate_ninja.sh [producto] [canal] [arch] [raíz] [directorio-de-salida]
# Variables: COSMIC_PLATFORM (qemu), COSMIC_DEVICE, COSMIC_PREPARE (auto|off), COSMIC_ALLOW_PYTHON_BUILDTOOLS (0)
set -euo pipefail

GEN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/gen"
die() { echo "generate_ninja: $*" >&2; exit 1; }
available() { local f; for f in "$1"/*.sh; do basename "$f" .sh; done | paste -sd' ' -; }

# RESTRICCIÓN CRÍTICA: Bloqueo de QtWebEngine y componentes web
export QT_NO_ENGINE="1"
export QT_WEBENGINE_DISABLED="1"

# Módulos de Qt permitidos para el SDK gráfico
export QT_MODULES="QtQuick,QtDeclarative,QtMultimedia"

PRODUCT="${1:-phone}"
CHANNEL="${2:-eventhorizon}"
TARGET_ARCH="${3:-arm64}"
TARGET="$TARGET_ARCH"
ROOT_DIR="${4:-.}"
BUILD_DIR="${5:-out/${PRODUCT}-${TARGET_ARCH}}"
PLATFORM="${COSMIC_PLATFORM:-qemu}"

BIN_DIR="$BUILD_DIR/bin"
TEMP_DIR="$BUILD_DIR/temp"
LOGS_DIR="$BUILD_DIR/logs"

# Entradas -> nombres de archivo y texto de comandos de shell: se validan ANTES de usarlas.
# (un nombre con ".." o "/" haría que `source gen/targets/$TARGET_ARCH.sh` ejecute OTRO script; y las
#  rutas con espacios, comillas o $ romperían o inyectarían código en los comandos de build.ninja.)
safe_name() { case "$2" in ''|*[!a-z0-9._-]*|.*|*..*) die "$1 no válido: '$2' (solo a-z 0-9 . _ - ; sin '..' ni punto inicial)" ;; esac; }
safe_path() { case "$2" in ''|*[!A-Za-z0-9_./+@,=-]*) die "$1 contiene caracteres que el shell o Ninja interpretarían: '$2' (usa solo letras, números y _ . / + @ , = -; mueve el árbol o usa un enlace simbólico)" ;; esac; }
safe_name producto "$PRODUCT"; safe_name canal "$CHANNEL"; safe_name arquitectura "$TARGET_ARCH"; safe_name plataforma "$PLATFORM"
safe_path "la raíz ($ROOT_DIR)" "$ROOT_DIR"; safe_path "el directorio de salida" "$BUILD_DIR"

[ -f "$GEN_DIR/targets/$TARGET_ARCH.sh" ] || die "arquitectura desconocida '$TARGET_ARCH' (disponibles: $(available "$GEN_DIR/targets"))"
[ -f "$GEN_DIR/platforms/$PLATFORM.sh" ] || die "plataforma desconocida '$PLATFORM' (disponibles: $(available "$GEN_DIR/platforms"))"

mkdir -p "$BIN_DIR" "$TEMP_DIR" "$LOGS_DIR" "$TEMP_DIR/kernel"
NINJA_FILE="$BUILD_DIR/build.ninja"

# Compilación cruzada por arquitectura objetivo (CROSS_PREFIX, CXX_COMPILER, KERNEL_ARCH, GO_ARCH, RUST_TARGET)
# shellcheck source=/dev/null
source "$GEN_DIR/targets/$TARGET_ARCH.sh"

JOBS="$(nproc)"

# Sysroot de C estáticas (toolchain/sysroot.sh). Solo para compilación cruzada y si existe.
# Rutas ABSOLUTAS: pkg-config las usa desde el directorio de cada crate.
CARGO_ENV=""
SYSROOT_DIR="$(cd "$ROOT_DIR" && pwd)/toolchain/sysroot-$TARGET_ARCH"
if [ "$TARGET_ARCH" != "x86_64" ] && [ -d "$SYSROOT_DIR/usr/lib/pkgconfig" ]; then
  CARGO_ENV="PKG_CONFIG_SYSROOT_DIR=$SYSROOT_DIR PKG_CONFIG_LIBDIR=$SYSROOT_DIR/usr/lib/pkgconfig:$SYSROOT_DIR/usr/share/pkgconfig PKG_CONFIG_ALLOW_CROSS=1"
fi

# Preparación automática de librerías del sysroot (solo arm64, que es lo que sabe construir toolchain/sysroot.sh).
# COSMIC_PREPARE=off lo desactiva. Con 'auto' se ejecuta únicamente si falta el sello o cambió el .lock.
PREPARE_ENABLED=0
PREPARE_ORDER=""
SYSROOT_STAMP="$SYSROOT_DIR/.cosmic-prepared"
SYSROOT_GPU_STAMP="$SYSROOT_DIR/.cosmic-prepared-gpu"
GPU_ALLOW_PYTHON="${COSMIC_ALLOW_PYTHON_BUILDTOOLS:-0}"
if [ "${COSMIC_PREPARE:-auto}" != "off" ] && [ "$TARGET_ARCH" = "arm64" ] \
   && [ -f "$ROOT_DIR/toolchain/sysroot.sh" ] && [ -f "$ROOT_DIR/toolchain/sysroot.lock" ]; then
  PREPARE_ENABLED=1
  PREPARE_ORDER=" || $SYSROOT_STAMP"
fi

# Pila gráfica (Vulkan-Loader + Mesa + GBM/EGL) como parte de 'all' y de la imagen:
#   COSMIC_GPU=auto (por defecto)  se incluye si ya está compilada (sello) o si diste COSMIC_ALLOW_PYTHON_BUILDTOOLS=1
#   COSMIC_GPU=on                  siempre; si falta Mesa y no hay permiso de Python, el build falla con un mensaje claro
#   COSMIC_GPU=off                 nunca (p. ej. un tester sin meson/mako); la imagen queda sin Mesa
GPU_ORDER=""
if [ "$PREPARE_ENABLED" = 1 ] && [ -f "$ROOT_DIR/toolchain/sysroot-gpu.sh" ] && [ -f "$ROOT_DIR/toolchain/sysroot-gpu.lock" ]; then
  case "${COSMIC_GPU:-auto}" in
    on)   GPU_ORDER=" || $SYSROOT_GPU_STAMP" ;;
    off)  : ;;
    auto) if [ -f "$SYSROOT_GPU_STAMP" ] || [ "$GPU_ALLOW_PYTHON" = 1 ]; then GPU_ORDER=" || $SYSROOT_GPU_STAMP"
          else echo "generate_ninja: Mesa no incluido (falta compilarlo): usa -allow-python-buildtools o 'prepare-gpu'; -gpu off lo silencia" >&2; fi ;;
    *)    die "COSMIC_GPU debe ser auto, on u off" ;;
  esac
  [ -z "$GPU_ORDER" ] || PREPARE_ORDER=" || $SYSROOT_STAMP $SYSROOT_GPU_STAMP"
fi

# Plataforma: decide el dispositivo (fragmento de kernel) y pasos extra. COSMIC_DEVICE siempre manda.
# shellcheck source=/dev/null
source "$GEN_DIR/platforms/$PLATFORM.sh"
DEVICE="${COSMIC_DEVICE:-$(platform_default_device)}"
[ -z "$DEVICE" ] || safe_name dispositivo "$DEVICE"
platform_check
DEVICE_FRAGMENT="$ROOT_DIR/device/$DEVICE/kernel.config"
PACKAGE_SCRIPT="$ROOT_DIR/tools/cosmic-build/ninja/package_image.sh"
KCONFIG_SCRIPT="$ROOT_DIR/tools/cosmic-build/ninja/kconfig_merge.sh"

for s in "$GEN_DIR"/sections/*.sh; do
  # shellcheck source=/dev/null
  source "$s"
done

{
  sec_header
  sec_stage1
  sec_stage2
  sec_stage3
  sec_sdk
  sec_groups
  sec_prepare
  platform_emit
} >"$NINJA_FILE"
