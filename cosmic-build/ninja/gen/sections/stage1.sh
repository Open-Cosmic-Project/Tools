# shellcheck shell=bash
# Etapa 1: kernel + initrd base (cinitd, csh, splash, sudo…)
# Se carga con `source` desde generate_ninja.sh; usa las variables que ahí se definen.
sec_stage1() {
cat <<EOF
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

# cshim: acceso directo de las tools (sps lo copia a /usr/apps/bin/<id>); sale del mismo paquete que clauncher
build $BIN_DIR/cshim: cargo_package | ALWAYS
  package = clauncher
  bin_name = cshim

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
  $BIN_DIR/cshim \
  $BIN_DIR/csh \
  $BIN_DIR/cosmic-splash \
  $BIN_DIR/corchd \
  $BIN_DIR/logengine \
  $BIN_DIR/cauthd \
  $BIN_DIR/cauth-pin \
  $BIN_DIR/cprivd \
  $BIN_DIR/sudo \
  | $PACKAGE_SCRIPT

EOF
}
