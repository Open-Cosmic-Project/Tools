# shellcheck shell=bash
# Cabecera: variables globales, include de rules.ninja y marcador ALWAYS
# Se carga con `source` desde generate_ninja.sh; usa las variables que ahí se definen.
sec_header() {
cat <<EOF
# Grafo de compilación generado por cosmic-build
# Producto: $PRODUCT | Canal: $CHANNEL | Objetivo: $TARGET_ARCH

ninja_required_version = 1.10

include $ROOT_DIR/tools/cosmic-build/ninja/rules.ninja

jobs = $JOBS
arch = $TARGET_ARCH
kernel_arch = $KERNEL_ARCH
kernel_target = $KERNEL_MAKE_TARGET
kernel_boot = $KERNEL_BOOT_DIR
go_arch = $GO_ARCH
rust_target = $RUST_TARGET
cargo_env = $CARGO_ENV
cross = $CROSS_PREFIX
cc = $CC_COMPILER
cxx = $CXX_COMPILER
product = $PRODUCT
channel = $CHANNEL
root_dir = $ROOT_DIR
out_dir = $BUILD_DIR

# Marcador phony para forzar verificación incremental
build ALWAYS: phony

EOF
}
