# shellcheck shell=bash
# SDK y bibliotecas nativas cargables CosmicUI (sin runtimes ni VMs)
# Se carga con `source` desde generate_ninja.sh; usa las variables que ahí se definen.
sec_sdk() {
cat <<EOF
# ==============================================================================
# SDK: Bibliotecas nativas cargables CosmicUI + validación C11/C++20 de la ABI
# ==============================================================================

build $BIN_DIR/libcosmic_ui_core.so: cargo_cdylib | ALWAYS
  package = cosmic-ui-core
  lib_name = cosmic_ui_core

build $TEMP_DIR/sdk/abi_check_c.stamp: cc_check $ROOT_DIR/sdk/cosmic-sdk/tests/abi_check_c.c | $ROOT_DIR/sdk/cosmic-sdk/include/cosmic_ui/cosmic_ui.h
  compiler = $CC_COMPILER
  std = -std=c11
  include_dir = $ROOT_DIR/sdk/cosmic-sdk/include

build $TEMP_DIR/sdk/abi_check_cpp.stamp: cc_check $ROOT_DIR/sdk/cosmic-sdk/tests/abi_check_cpp.cpp | $ROOT_DIR/sdk/cosmic-sdk/include/cosmic_ui/cosmic_ui.h
  compiler = $CXX_COMPILER
  std = -std=c++20
  include_dir = $ROOT_DIR/sdk/cosmic-sdk/include

EOF
}
