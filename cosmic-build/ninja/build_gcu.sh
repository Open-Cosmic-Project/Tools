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
# --- Fuentes: si el árbol no trae 'configure' (checkout de git), se genera en una copia ------------
# bootstrap necesita gnulib: se usa un checkout local fijado con GNULIB_SRCDIR (sin red implícita).
#   git clone https://git.savannah.gnu.org/git/gnulib.git ~/Dev/gnulib   y   export GNULIB_SRCDIR=~/Dev/gnulib
CONF_SRC="$SRC_DIR"
if [ ! -x "$SRC_DIR/configure" ]; then
    PREP_DIR="$WORK_DIR/src"
    MARK="$PREP_DIR/.cosmic-prepared"
    need_prep=0
    if [ ! -f "$MARK" ] || [ ! -x "$PREP_DIR/configure" ]; then
        need_prep=1
    elif [ -n "$(find "$SRC_DIR" -path "$SRC_DIR/.git" -prune -o -type f -newer "$MARK" -print -quit)" ]; then
        need_prep=1
    fi
    if [ "$need_prep" -eq 1 ]; then
        for t in autoconf automake autopoint gperf makeinfo rsync perl; do
            command -v "$t" >/dev/null || die "Falta '$t' para ejecutar bootstrap (ejecuta toolchain/prebuilds.sh)"
        done
        GNULIB_SRCDIR="${GNULIB_SRCDIR:-$ROOT_DIR/out/cache/gnulib}"
        [ -x "$GNULIB_SRCDIR/gnulib-tool" ] || die "No hay gnulib en $GNULIB_SRCDIR. Ejecuta:
   toolchain/prebuilds.sh --fetch-gnulib      (o define GNULIB_SRCDIR con tu propio checkout)"
        [ -x "$GNULIB_SRCDIR/gnulib-tool" ] || die "GNULIB_SRCDIR=$GNULIB_SRCDIR no contiene gnulib-tool"
        if [ -f "$SRC_DIR/GNULIB_COMMIT" ]; then
            want="$(tr -d '[:space:]' < "$SRC_DIR/GNULIB_COMMIT")"
            have="$(git -C "$GNULIB_SRCDIR" rev-parse HEAD 2>/dev/null || true)"
            [ "$want" = "$have" ] || die "gnulib en $GNULIB_SRCDIR está en '${have:-?}', y gcu-fc espera $want
   git -C $GNULIB_SRCDIR checkout $want"
        fi
        log "Copiando fuentes y ejecutando ./bootstrap (solo cuando cambian) ..."
        rm -rf "$PREP_DIR"; mkdir -p "$PREP_DIR"
        rsync -a --exclude='.git' "$SRC_DIR/" "$PREP_DIR/"
        if [ ! -f "$PREP_DIR/.tarball-version" ]; then
            ver="$(sed -n 's/^\* Noteworthy changes in release \([0-9][0-9.]*\).*/\1/p' "$PREP_DIR/NEWS" | head -n1)"
            echo "${GCU_VERSION:-${ver:-9.12}}" > "$PREP_DIR/.tarball-version"
        fi
        ( cd "$PREP_DIR" && ./bootstrap --skip-po --copy --no-git --gnulib-srcdir="$GNULIB_SRCDIR" )
        [ -x "$PREP_DIR/configure" ] || die "bootstrap terminó sin generar configure"
        touch "$MARK"
    else
        log "Reutilizando árbol preparado en $PREP_DIR"
    fi
    CONF_SRC="$PREP_DIR"
fi
if [ -f "$CONF_SRC/config.status" ]; then
    die "$CONF_SRC ya fue configurado dentro del árbol. Ejecuta 'make distclean' allí."
fi
command -v "${CROSS_PREFIX}gcc" >/dev/null || die "Falta ${CROSS_PREFIX}gcc (ejecuta toolchain/prebuilds.sh)"

# --- CFLAGS/LDFLAGS: se leen de build.mk solo si existe, con coincidencia exacta -------------------
mk_var() {   # build.mk tiene sintaxis de shell (VAR="...", con $OTRA_VAR): se evalúa en un subshell
    local f="$SRC_DIR/build.mk"
    [ -f "$f" ] || return 0
    ( set +eu; . "$f" >/dev/null 2>&1; eval "printf '%s' \"\${$1:-}\"" )
}
CFLAGS_EXTRA="$(mk_var CFLAGS)"
LDFLAGS_EXTRA="$(mk_var LDFLAGS)"
case "$CFLAGS_EXTRA$LDFLAGS_EXTRA" in
    *\$*) die "build.mk deja variables sin resolver: CFLAGS=[$CFLAGS_EXTRA] LDFLAGS=[$LDFLAGS_EXTRA]" ;;
esac
# -pie en LDFLAGS global rompe las bibliotecas compartidas de coreutils (libstdbuf.so): el gcc cruzado
# ya genera ejecutables PIE por defecto, así que se descarta aquí.
LDFLAGS_EXTRA="$(printf '%s' "$LDFLAGS_EXTRA" | sed -E 's/(^|[[:space:]])-(no-)?pie([[:space:]]|$)/ /g; s/^[[:space:]]+//; s/[[:space:]]+$//')"
log "CFLAGS de build.mk: ${CFLAGS_EXTRA:-(ninguno)}"
log "LDFLAGS de build.mk: ${LDFLAGS_EXTRA:-(ninguno)}"

CC_BIN="${CROSS_PREFIX}gcc"
if command -v ccache >/dev/null 2>&1; then CC_BIN="ccache $CC_BIN"; fi

mkdir -p "$BUILD_DIR" "$STAGE_DIR"

# --- Configuración (solo la primera vez o si cambian los argumentos) -----------------------------
BUILD_TRIPLET="$("$CONF_SRC/build-aux/config.guess")"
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
      "$CONF_SRC/configure" "${CONF_ARGS[@]}" \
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
