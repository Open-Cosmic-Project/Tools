# shellcheck shell=bash
# Preparación de toolchain: cosmic-build llama a toolchain/sysroot.sh (y opcionalmente sysroot-gpu.sh) cuando faltan.
# Nunca usa --update-*: compila exactamente lo que dicen los .lock. Se vuelve a ejecutar solo si cambia el .lock o el script.
sec_prepare() {
  [ "${PREPARE_ENABLED:-0}" = 1 ] || return 0
  cat <<EOF2

# ==============================================================================
# PREPARACIÓN: librerías C del sysroot (se omite si ya están compiladas)
# ==============================================================================
rule sysroot_static
  command = $ROOT_DIR/toolchain/sysroot.sh && touch \$out
  description = sysroot estático ($TARGET_ARCH): libdrm, libinput, libxkbcommon, seatd…
  pool = console

rule sysroot_gpu
  # El permiso de Python NO va aquí: viaja en el entorno de ninja (cosmic-build lo pone con -allow-python-buildtools).
  # Si estuviera en la línea de comando, cambiarlo invalidaría el sello y volvería a ejecutar el script.
  command = $ROOT_DIR/toolchain/sysroot-gpu.sh && touch \$out
  description = sysroot gráfico ($TARGET_ARCH): Vulkan-Loader + Mesa (virtio/virgl) + GBM/EGL
  pool = console

build $SYSROOT_STAMP: sysroot_static | $ROOT_DIR/toolchain/sysroot.sh $ROOT_DIR/toolchain/sysroot.lock

build prepare: phony $SYSROOT_STAMP
EOF2
  if [ -f "$ROOT_DIR/toolchain/sysroot-gpu.sh" ]; then
    cat <<EOF2

# Mesa tarda: NO forma parte de 'all'. Se pide con: cosmic-build ... prepare-gpu  (requiere COSMIC_ALLOW_PYTHON_BUILDTOOLS=1)
build $SYSROOT_GPU_STAMP: sysroot_gpu | $SYSROOT_STAMP $ROOT_DIR/toolchain/sysroot-gpu.sh $ROOT_DIR/toolchain/sysroot-gpu.lock

build prepare-gpu: phony $SYSROOT_GPU_STAMP
EOF2
  fi
}
