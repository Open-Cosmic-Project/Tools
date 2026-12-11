# shellcheck shell=bash
# VirtualBox: invitado x86_64 en un PC x86 (VirtualBox no emula ARM64; solo lo ejecuta en anfitriones ARM).
# Añade `build vbox` = disco VDI listo para adjuntar a una VM con EFI activado.
platform_default_device() { echo "vbox-$PRODUCT-$TARGET_ARCH"; }
platform_check() {
  [ "$TARGET_ARCH" = x86_64 ] || die "VirtualBox solo ejecuta invitados x86_64 en un PC x86: usa -target x86_64 (ARM64 exige un anfitrión ARM)"
}
platform_emit() {
  cat <<EOF2

# --- Plataforma VirtualBox: imagen raw -> VDI (con qemu-img, no hace falta VirtualBox para compilar) ---
rule qemu_img_vdi
  command = qemu-img convert -f raw -O vdi \$in \$out
  description = VDI \$out

build $BIN_DIR/cosmicos-$PRODUCT-$TARGET_ARCH.vdi: qemu_img_vdi $BIN_DIR/cosmicos-$PRODUCT-$TARGET_ARCH.img

build vbox: phony $BIN_DIR/cosmicos-$PRODUCT-$TARGET_ARCH.vdi
EOF2
}
