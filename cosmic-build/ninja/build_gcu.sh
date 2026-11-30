#!/usr/bin/env bash
# build_gcu.sh — Construcción de GNU Coreutils (core/gcu-fc) para CosmicOS
#
# Uso: build_gcu.sh <arch> <product> <channel> <root_dir> <stamp>
#   <stamp>  archivo que Ninja espera como salida, p. ej. out/phone-arm64/temp/gcu/stamp
#
# Resultado (junto al stamp):
#   <dir del stamp>/build/   compilación fuera del árbol
#   <dir del stamp>/root/    instalación en staging (DESTDIR), con usr/bin/coreutils y los enlaces
#
# Estado: BETA, sin probar contra el código real de gcu-fc.
set -euo pipefail

ARCH="${1:?arch}"
PRODUCT="${2:?product}"      # reservado (no se usa todavía)
CHANNEL="${3:?channel}"      # reservado (no se usa todavía)
ROOT_DIR="${4:?root_dir}"
STAMP="${5:?stamp}"

SRC_DIR="$ROOT_DIR/core/gcu-fc"
WORK_DIR="$(dirname "$STAMP")"
BUILD_DIR="$WORK_DIR/build"
STAGE_DIR="$WORK_DIR/root"

log() { echo "[GCU] $*"; }
die() { echo "[GCU] ✗ $*" >&2; exit 1; }

case "$ARCH" in
    arm64)   HOST_TRIPLET="aarch64-linux-gnu" ;;
    riscv64) HOST_TRIPLET="riscv64-linux-gnu" ;;
    native)  HOST_TRIPLET="" ;;
    *) die "Arquitectura no soportada: $ARCH" ;;
esac
CROSS_PREFIX="${HOST_TRIPLET:+$HOST_TRIPLET-}"

# --- Comprobaciones previas ---------------------------------------------------------------------
[ -d "$SRC_DIR" ] || die "No existe $SRC_DIR (¿falta 'repo sync' del grupo con core/gcu-fc?)"
if [ ! -x "$SRC_DIR/configure" ]; then
    die "$SRC_DIR/configure no existe. El repo contiene fuentes de git (sin 'configure'):
   usa un tarball de release (coreutils-X.Y.tar.xz) o ejecuta './bootstrap' una vez
   (requiere autoconf, automake, gettext, gperf, texinfo, rsync y acceso a gnulib)."
fi
if [ -f "$SRC_DIR/config.status" ]; then
    die "$SRC_DIR ya fue configurado dentro del árbol. Ejecuta 'make distclean' allí:
   configure no admite compilar fuera del árbol si el árbol de fuentes está configurado."
fi
command -v "${CROSS_PREFIX}gcc" >/dev/null || die "Falta ${CROSS_PREFIX}gcc (ejecuta toolchain/prebuilds.sh)"

# --- CFLAGS/LDFLAGS: se leen de build.mk solo si existe, con coincidencia exacta -------------------
mk_var() {
    local f="$SRC_DIR/build.mk"
    [ -f "$f" ] || return 0
    sed -n "s/^$1[[:space:]]*[:+]\{0,1\}=[[:space:]]*//p" "$f" | head -n1 | tr -d '"'
}
CFLAGS_EXTRA="$(mk_var CFLAGS)"
LDFLAGS_EXTRA="$(mk_var LDFLAGS)"

CC_BIN="${CROSS_PREFIX}gcc"
if command -v ccache >/dev/null 2>&1; then CC_BIN="ccache $CC_BIN"; fi

mkdir -p "$BUILD_DIR" "$STAGE_DIR"

# --- Configuración (solo la primera vez o si cambian los argumentos) -----------------------------
BUILD_TRIPLET="$("$SRC_DIR/build-aux/config.guess")"
CONF_ARGS=(
    --prefix=/usr
    ${HOST_TRIPLET:+--host="$HOST_TRIPLET"}
    --build="$BUILD_TRIPLET"
    --enable-single-binary=symlinks   # un binario 'coreutils' + enlaces simbólicos
    --disable-nls
    --disable-acl
    --disable-xattr
    --disable-libcap
    --without-selinux                  # se activará cuando el SELinux de CosmicOS esté listo
    --without-libgmp
    --disable-dependency-tracking
)
CONF_KEY="$(printf '%s\n' "${CONF_ARGS[@]}" "CC=$CC_BIN" "CFLAGS=$CFLAGS_EXTRA" "LDFLAGS=$LDFLAGS_EXTRA" | sha256sum | cut -d' ' -f1)"

if [ ! -f "$BUILD_DIR/config.status" ] || [ "$(cat "$BUILD_DIR/.conf-key" 2>/dev/null)" != "$CONF_KEY" ]; then
    log "Configurando coreutils para $ARCH ($HOST_TRIPLET) ..."
    ( cd "$BUILD_DIR" && \
      "$SRC_DIR/configure" "${CONF_ARGS[@]}" \
          CC="$CC_BIN" \
          CFLAGS="-O2 $CFLAGS_EXTRA" \
          LDFLAGS="$LDFLAGS_EXTRA" )
    echo "$CONF_KEY" > "$BUILD_DIR/.conf-key"
else
    log "Reutilizando configuración existente"
fi

# --- Compilación e instalación en staging -------------------------------------------------------
log "Compilando ..."
make -C "$BUILD_DIR" -j"$(nproc)"

log "Instalando en staging: $STAGE_DIR"
rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR"
make -C "$BUILD_DIR" install DESTDIR="$STAGE_DIR" STRIP="${CROSS_PREFIX}strip"

# Quitar lo que no hace falta en el initrd
rm -rf "$STAGE_DIR/usr/share" "$STAGE_DIR/usr/libexec"
[ -x "$STAGE_DIR/usr/bin/coreutils" ] || die "No se generó usr/bin/coreutils (¿falló --enable-single-binary?)"
"${CROSS_PREFIX}strip" "$STAGE_DIR/usr/bin/coreutils" 2>/dev/null || true

# Comprobar dependencias dinámicas (deben ser solo las que ya copia package_image.sh)
if command -v "${CROSS_PREFIX}readelf" >/dev/null; then
    needed="$("${CROSS_PREFIX}readelf" -d "$STAGE_DIR/usr/bin/coreutils" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' | tr '\n' ' ')"
    log "NEEDED de coreutils: $needed"
fi

n_links="$(find "$STAGE_DIR/usr/bin" -type l | wc -l)"
log "✓ coreutils listo: 1 binario + $n_links enlaces en $STAGE_DIR/usr/bin"
touch "$STAMP"
