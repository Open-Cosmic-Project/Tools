# shellcheck shell=bash
# Teléfono/tablet real: COSMIC_DEVICE=<carpeta en device/> es OBLIGATORIO.
platform_default_device() { echo "${COSMIC_DEVICE:-}"; }
platform_check() {
  [ -n "$DEVICE" ] || die "COSMIC_PLATFORM=device necesita COSMIC_DEVICE=<carpeta en device/>"
  [ -d "$ROOT_DIR/device/$DEVICE" ] || die "no existe $ROOT_DIR/device/$DEVICE"
}
platform_emit() { :; }
