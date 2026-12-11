# shellcheck shell=bash
# Etapa 3: fusión final en la UKI y disco único
# Se carga con `source` desde generate_ninja.sh; usa las variables que ahí se definen.
sec_stage3() {
cat <<EOF
# ==============================================================================
# ETAPA 3: Fusión Final en la UKI y Bundle de Disco Único
# ==============================================================================

build $BIN_DIR/cosmicos-$PRODUCT-$TARGET_ARCH.img: package_uki \
  $BIN_DIR/Image.gz \
  $TEMP_DIR/initrd-base.img \
  $TEMP_DIR/system-ui.img \
  | $PACKAGE_SCRIPT

EOF
}
