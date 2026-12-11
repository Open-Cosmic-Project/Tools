# shellcheck shell=bash
# Plataforma QEMU (por defecto): fragmento de kernel device/qemu-<producto>-<arch>/kernel.config
platform_default_device() { echo "qemu-$PRODUCT-$TARGET_ARCH"; }
platform_check() { :; }
platform_emit() { :; }
