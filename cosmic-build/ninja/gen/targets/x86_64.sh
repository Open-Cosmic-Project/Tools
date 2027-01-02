# shellcheck shell=bash
# OJO: la ruta x86_64 aún no tiene sysroot propio ni se ha probado la UKI/kernel (bzImage en vez de Image.gz).
CROSS_PREFIX=""
CC_COMPILER="gcc"
CXX_COMPILER="g++"
KERNEL_ARCH="x86_64"
GO_ARCH="amd64"
RUST_TARGET="x86_64-unknown-linux-gnu"
KERNEL_MAKE_TARGET="bzImage"   # objetivo de make (imagen de kernel)
KERNEL_BOOT_DIR="x86"          # arch/<dir>/boot (x86_64 usa arch/x86)
