# shellcheck shell=bash
CROSS_PREFIX="aarch64-linux-gnu-"
CXX_COMPILER="aarch64-linux-gnu-g++"
KERNEL_ARCH="arm64"
GO_ARCH="arm64"
RUST_TARGET="aarch64-unknown-linux-gnu"
KERNEL_MAKE_TARGET="Image.gz"   # objetivo de make (imagen de kernel)
KERNEL_BOOT_DIR="arm64"          # arch/<dir>/boot (x86_64 usa arch/x86)
