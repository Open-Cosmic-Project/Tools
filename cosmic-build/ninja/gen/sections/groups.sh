# shellcheck shell=bash
# Metas y agrupaciones (milestone1, ui, image, all…)
# Se carga con `source` desde generate_ninja.sh; usa las variables que ahí se definen.
sec_groups() {
cat <<EOF
# --- Metas y Agrupaciones ---
build milestone1: phony \
  $BIN_DIR/cinitd \
  $BIN_DIR/kernel-root \
  $BIN_DIR/clauncher \
  $BIN_DIR/cshim \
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
  $BIN_DIR/cosmic-term \
  $BIN_DIR/creationde

build sdk: phony \
  $BIN_DIR/libcosmic_ui_core.so \
  $TEMP_DIR/sdk/abi_check_c.stamp \
  $TEMP_DIR/sdk/abi_check_cpp.stamp

build stage1: phony $TEMP_DIR/initrd-base.img

build stage2: phony $TEMP_DIR/system-ui.img

build uki: phony $BIN_DIR/cosmicos-$PRODUCT-$TARGET_ARCH.img

build image: phony $BIN_DIR/cosmicos-$PRODUCT-$TARGET_ARCH.img

build all: phony $BIN_DIR/cosmicos-$PRODUCT-$TARGET_ARCH.img

default all
EOF
}
