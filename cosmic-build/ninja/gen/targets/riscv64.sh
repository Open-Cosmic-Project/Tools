# shellcheck shell=bash
CROSS_PREFIX="riscv64-linux-gnu-"
CXX_COMPILER="g++"
KERNEL_ARCH="riscv"
GO_ARCH="riscv64"
RUST_TARGET="riscv64gc-unknown-linux-gnu"
KERNEL_MAKE_TARGET="Image.gz"   # objetivo de make (imagen de kernel)
KERNEL_BOOT_DIR="riscv"          # arch/<dir>/boot (x86_64 usa arch/x86)
