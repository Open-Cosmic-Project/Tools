#!/usr/bin/env bash
#
# generate_ninja.sh — Generador del grafo de compilación build.ninja para CosmicOS
#
# 100% Bash puro, sin dependencias de Python ni runtimes ajenos.
#
set -euo pipefail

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

BIN_DIR="$BUILD_DIR/bin"
TEMP_DIR="$BUILD_DIR/temp"
LOGS_DIR="$BUILD_DIR/logs"

mkdir -p "$BIN_DIR" "$TEMP_DIR" "$LOGS_DIR" "$TEMP_DIR/kernel"
NINJA_FILE="$BUILD_DIR/build.ninja"

# Configuración de compilación cruzada por arquitectura objetivo
CROSS_PREFIX=""
CXX_COMPILER="g++"
KERNEL_ARCH="arm64"
GO_ARCH="arm64"
RUST_TARGET="aarch64-unknown-linux-gnu"

if [ "$TARGET_ARCH" = "arm64" ]; then
  CROSS_PREFIX="aarch64-linux-gnu-"
  CXX_COMPILER="aarch64-linux-gnu-g++"
  KERNEL_ARCH="arm64"
  GO_ARCH="arm64"
  RUST_TARGET="aarch64-unknown-linux-gnu"
elif [ "$TARGET_ARCH" = "riscv64" ]; then
  CROSS_PREFIX="riscv64-linux-gnu-"
  CXX_COMPILER="g++"
  KERNEL_ARCH="riscv"
  GO_ARCH="riscv64"
  RUST_TARGET="riscv64gc-unknown-linux-gnu"
elif [ "$TARGET_ARCH" = "x86_64" ]; then
  CROSS_PREFIX=""
  CXX_COMPILER="g++"
  KERNEL_ARCH="x86_64"
  GO_ARCH="amd64"
  RUST_TARGET="x86_64-unknown-linux-gnu"
fi

JOBS="$(nproc)"

# Sysroot de C estáticas (toolchain/sysroot.sh). Solo para compilación cruzada y si existe.
# Rutas ABSOLUTAS: pkg-config las usa desde el directorio de cada crate.
CARGO_ENV=""
SYSROOT_DIR="$(cd "$ROOT_DIR" && pwd)/toolchain/sysroot-$TARGET_ARCH"
if [ "$TARGET_ARCH" != "x86_64" ] && [ -d "$SYSROOT_DIR/usr/lib/pkgconfig" ]; then
  CARGO_ENV="PKG_CONFIG_SYSROOT_DIR=$SYSROOT_DIR PKG_CONFIG_LIBDIR=$SYSROOT_DIR/usr/lib/pkgconfig:$SYSROOT_DIR/usr/share/pkgconfig PKG_CONFIG_ALLOW_CROSS=1"
fi

# Dispositivo cuyo fragmento de kernel se fusiona sobre el defconfig del producto.
# Por ahora QEMU; para un teléfono real: COSMIC_DEVICE=<carpeta en device/>
DEVICE="${COSMIC_DEVICE:-qemu-$PRODUCT-$TARGET_ARCH}"
DEVICE_FRAGMENT="$ROOT_DIR/device/$DEVICE/kernel.config"
PACKAGE_SCRIPT="$ROOT_DIR/tools/cosmic-build/ninja/package_image.sh"
KCONFIG_SCRIPT="$ROOT_DIR/tools/cosmic-build/ninja/kconfig_merge.sh"

cat <<EOF >"$NINJA_FILE"
# Grafo de compilación generado por cosmic-build
# Producto: $PRODUCT | Canal: $CHANNEL | Objetivo: $TARGET_ARCH

ninja_required_version = 1.10

include $ROOT_DIR/tools/cosmic-build/ninja/rules.ninja

jobs = $JOBS
arch = $TARGET_ARCH
kernel_arch = $KERNEL_ARCH
go_arch = $GO_ARCH
rust_target = $RUST_TARGET
cargo_env = $CARGO_ENV
cross = $CROSS_PREFIX
cxx = $CXX_COMPILER
product = $PRODUCT
channel = $CHANNEL
root_dir = $ROOT_DIR
out_dir = $BUILD_DIR

# Marcador phony para forzar verificación incremental
build ALWAYS: phony

# ==============================================================================
# ETAPA 1: Kernel + Base Initrd / Cmdline (CSH, Splash, CinitD)
# ==============================================================================

# --- Kernel Linux ---
build $ROOT_DIR/kernel/linux/.config: kernel_config $ROOT_DIR/kernel/configs/cosmicos_defconfig_$TARGET_ARCH $DEVICE_FRAGMENT | $KCONFIG_SCRIPT
  kernel_dir = $ROOT_DIR/kernel/linux
  config_file = $ROOT_DIR/kernel/configs/cosmicos_defconfig_$TARGET_ARCH
  device_fragment = $DEVICE_FRAGMENT

build $BIN_DIR/Image.gz: kernel_image $ROOT_DIR/kernel/linux/.config
  kernel_dir = $ROOT_DIR/kernel/linux

# --- Binarios base y early init ---
build $BIN_DIR/cinitd: cargo_package | ALWAYS
  package = cinitd
  bin_name = cinitd

build $BIN_DIR/kernel-root: cargo_package | ALWAYS
  package = kernel-root
  bin_name = kernel-root

build $BIN_DIR/clauncher: cargo_package | ALWAYS
  package = clauncher
  bin_name = clauncher

build $BIN_DIR/csh: csh_build | ALWAYS

build $BIN_DIR/cosmic-splash: cargo_package | ALWAYS
  package = cosmic-splash
  bin_name = cosmic-splash

build $BIN_DIR/corchd: go_build | ALWAYS
  source_dir = $ROOT_DIR/core/corchd

build $TEMP_DIR/gcu/stamp: gcu_build | $ROOT_DIR/tools/cosmic-build/ninja/build_gcu.sh
  target_arch = $TARGET_ARCH

build $BIN_DIR/logengine: cpp_binary $ROOT_DIR/tools/cosmic-build/src/log_engine/LogEngine.cpp

# --- sudo sin setuid (componente base de la imagen, no un .sps) ---
# cauthd: PIN/biometría y tokens. cprivd: broker de elevación. sudo: cliente.
build $BIN_DIR/cauthd: cargo_package | ALWAYS
  package = cauthd
  bin_name = cauthd

build $BIN_DIR/cauth-pin: cargo_package | ALWAYS
  package = cauthd
  bin_name = cauth-pin

build $BIN_DIR/cprivd: cargo_package | ALWAYS
  package = cprivd
  bin_name = cprivd

build $BIN_DIR/sudo: cargo_package | ALWAYS
  package = cprivd
  bin_name = sudo

# --- Empaquetado Etapa 1: Initrd Base ---
build $TEMP_DIR/initrd-base.img: package_base_initrd $TEMP_DIR/gcu/stamp \
  $BIN_DIR/Image.gz \
  $BIN_DIR/cinitd \
  $BIN_DIR/kernel-root \
  $BIN_DIR/clauncher \
  $BIN_DIR/csh \
  $BIN_DIR/cosmic-splash \
  $BIN_DIR/corchd \
  $BIN_DIR/logengine \
  $BIN_DIR/cauthd \
  $BIN_DIR/cauth-pin \
  $BIN_DIR/cprivd \
  $BIN_DIR/sudo \
  | $PACKAGE_SCRIPT

# ==============================================================================
# ETAPA 2: Interfaz Gráfica / UI (PhanteonWM, CreationDE, Cboard)
# ==============================================================================

build $BIN_DIR/phanteonwm: cargo_package | ALWAYS
  package = phanteonwm
  bin_name = phanteonwm

build $BIN_DIR/cboard: cargo_package | ALWAYS
  package = cboard
  bin_name = cboard

build $BIN_DIR/creationde: cpp_binary $ROOT_DIR/ui/creationde/src/main.cpp


# sps (CLI en Go) y sps-engine (motor en Rust): SIEMPRE juntos y en la misma etapa
build $BIN_DIR/sps: go_build | ALWAYS
  source_dir = $ROOT_DIR/pkg/sps/sps-cli/cmd/sps

build $BIN_DIR/sps-engine: cargo_standalone | ALWAYS
  manifest = $ROOT_DIR/pkg/sps/sps-engine/Cargo.toml
  bin_name = sps-engine

build $BIN_DIR/cosmic-repo: cargo_package | ALWAYS
  package = cosmic-repo
  bin_name = cosmic-repo

# --- Empaquetado Etapa 2: Imagen UI ---
build $TEMP_DIR/system-ui.img: package_ui_image \
  $BIN_DIR/phanteonwm \
  $BIN_DIR/creationde \
  $BIN_DIR/cboard \
  $BIN_DIR/sps \
  $BIN_DIR/sps-engine \
  $BIN_DIR/cosmic-repo \
  | $PACKAGE_SCRIPT

# ==============================================================================
# ETAPA 3: Fusión Final en la UKI y Bundle de Disco Único
# ==============================================================================

build $BIN_DIR/cosmicos-$PRODUCT-$TARGET_ARCH.img: package_uki \
  $BIN_DIR/Image.gz \
  $TEMP_DIR/initrd-base.img \
  $TEMP_DIR/system-ui.img \
  | $PACKAGE_SCRIPT

# --- Metas y Agrupaciones ---
build milestone1: phony \
  $BIN_DIR/cinitd \
  $BIN_DIR/kernel-root \
  $BIN_DIR/clauncher \
  $BIN_DIR/sps \
  $BIN_DIR/sps-engine \
  $BIN_DIR/cosmic-repo \
  $BIN_DIR/corchd \
  $BIN_DIR/logengine \
  $BIN_DIR/cauthd \
  $BIN_DIR/cauth-pin \
  $BIN_DIR/cprivd \
  $BIN_DIR/sudo

build sudo: phony \
  $BIN_DIR/cauthd \
  $BIN_DIR/cauth-pin \
  $BIN_DIR/cprivd \
  $BIN_DIR/sudo

build kernel: phony $BIN_DIR/Image.gz

build csh: phony $BIN_DIR/csh

build cmdline: phony $BIN_DIR/csh

build ui: phony \
  $BIN_DIR/phanteonwm \
  $BIN_DIR/cboard \
  $BIN_DIR/creationde

build stage1: phony $TEMP_DIR/initrd-base.img

build stage2: phony $TEMP_DIR/system-ui.img

build uki: phony $BIN_DIR/cosmicos-$PRODUCT-$TARGET_ARCH.img

build image: phony $BIN_DIR/cosmicos-$PRODUCT-$TARGET_ARCH.img

build all: phony $BIN_DIR/cosmicos-$PRODUCT-$TARGET_ARCH.img

default all
EOF
