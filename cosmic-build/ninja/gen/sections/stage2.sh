# shellcheck shell=bash
# Etapa 2: UI (phanteonwm, creationde, cboard) + sps/sps-engine
# Se carga con `source` desde generate_ninja.sh; usa las variables que ahí se definen.
sec_stage2() {
cat <<EOF
# ==============================================================================
# ETAPA 2: Interfaz Gráfica / UI (PhanteonWM, CreationDE, Cboard)
# ==============================================================================

build $BIN_DIR/phanteonwm: cargo_package | ALWAYS$PREPARE_ORDER
  package = phanteonwm
  bin_name = phanteonwm

build $BIN_DIR/cboard: cargo_package | ALWAYS
  package = cboard
  bin_name = cboard

# Terminal (iced + alacritty_terminal): dinámica contra glibc; libvulkan/libwayland/libxkbcommon se abren con dlopen
build $BIN_DIR/cosmic-term: cargo_package | ALWAYS
  package = cosmic-term
  bin_name = cosmic-term

# Shell gráfica (glass-core + wgpu/Vulkan + SCTK LayerShell/XDG): libvulkan/libwayland se cargan en runtime
build $BIN_DIR/creationde: cargo_package | ALWAYS$PREPARE_ORDER
  package = creationde
  bin_name = creationde


# sps (CLI en Go) y sps-engine (motor en Rust): SIEMPRE juntos y en la misma etapa
build $BIN_DIR/sps: go_build | ALWAYS
  source_dir = $ROOT_DIR/pkg/sps/sps-cli/cmd/sps

build $BIN_DIR/sps-engine: cargo_standalone | ALWAYS
  manifest = $ROOT_DIR/pkg/sps/sps-engine/Cargo.toml
  bin_name = sps-engine

build $BIN_DIR/cosmic-repo: cargo_package | ALWAYS
  package = cosmic-repo
  bin_name = cosmic-repo

# --- Empaquetado Etapa 2: Imagen UI ---
build $TEMP_DIR/system-ui.img: package_ui_image \
  $BIN_DIR/phanteonwm \
  $BIN_DIR/creationde \
  $BIN_DIR/cboard \
  $BIN_DIR/cosmic-term \
  $BIN_DIR/sps \
  $BIN_DIR/sps-engine \
  $BIN_DIR/cosmic-repo \
  | $PACKAGE_SCRIPT$GPU_ORDER

EOF
}
