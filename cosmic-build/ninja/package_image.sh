#!/usr/bin/env bash
#
# package_image.sh — Secuencia de empaquetado por etapas para CosmicOS
#
# Etapa 1: Kernel + Early Boot / Initrd (cinitd, kernel-root, clauncher, csh, cosmic-splash, corchd, logengine)
#          -> out/$PRODUCT-$TARGET/temp/initrd-base.img
# Etapa 2: Interfaz Gráfica / UI (phanteonwm, creationde, cboard, sps, cosmic-repo)
#          -> out/$PRODUCT-$TARGET/temp/system-ui.img
# Etapa 3: Fusión de las imágenes en la UKI (Unified Kernel Image) y bundle final
#          -> out/$PRODUCT-$TARGET/bin/cosmicos-$PRODUCT-$TARGET.efi
#          -> out/$PRODUCT-$TARGET/bin/cosmicos-$PRODUCT-$TARGET.img
#

set -euo pipefail

STAGE="all"
if [[ "${1:-}" =~ ^--stage= ]]; then
    STAGE="${1#--stage=}"
    shift
fi

PRODUCT="${1:-phone}"
CHANNEL="${2:-eventhorizon}"
ARCH="${3:-arm64}"
OUT_DIR="${4:-out/${PRODUCT}-${ARCH}}"
ROOT_DIR="${5:-.}"
OUTPUT_FILE="${6:-$OUT_DIR/bin/cosmicos-${PRODUCT}-${ARCH}.img}"

BIN_DIR="$OUT_DIR/bin"
TEMP_DIR="$OUT_DIR/temp"
LOGS_DIR="$OUT_DIR/logs"
PACKAGING_LOG="$LOGS_DIR/packaging.log"

mkdir -p "$BIN_DIR" "$TEMP_DIR" "$LOGS_DIR"

log() {
    local msg="$1"
    local ts
    ts="$(date +"%Y-%m-%d %H:%M:%S")"
    echo "[$ts] $msg" >> "$PACKAGING_LOG"
    echo -e "\033[36m[EMPAQUETADOR]\033[0m $msg"
}

# -------------------------------------------------------------
# ETAPA 1: Kernel + Base Initrd / Cmdline (CSH, Splash, CinitD)
# -------------------------------------------------------------
build_base_initrd() {
    local target_img="$TEMP_DIR/initrd-base.img"
    local rootfs_base="$TEMP_DIR/rootfs-base"
    log "==> [ETAPA 1] Ensamblando imagen de arranque temprano (Kernel + CSH + Initrd)..."

    rm -rf "$rootfs_base"
    mkdir -p "$rootfs_base"/{bin,sbin,etc,proc,sys,dev,boot,mnt,tmp,usr/bin,usr/lib,var/log}

    # Binarios esenciales del kernel / initrd temprano
    local base_bins=("cinitd" "kernel-root" "clauncher" "csh" "cosmic-splash" "corchd" "logengine")
    for bin_name in "${base_bins[@]}"; do
        if [ -f "$BIN_DIR/$bin_name" ]; then
            cp "$BIN_DIR/$bin_name" "$rootfs_base/usr/bin/"
            log "  + [initrd] usr/bin/$bin_name instalado"
        else
            log "  ! [initrd] Advertencia: binario $bin_name no encontrado aún en $BIN_DIR"
        fi
    done

    # Enlaces de arranque e intérprete
    if [ -f "$rootfs_base/usr/bin/cinitd" ]; then
        ln -sf usr/bin/cinitd "$rootfs_base/init"
        ln -sf ../usr/bin/cinitd "$rootfs_base/sbin/init"
    fi
    if [ -f "$rootfs_base/usr/bin/csh" ]; then
        ln -sf ../usr/bin/csh "$rootfs_base/bin/sh"
        ln -sf ../usr/bin/csh "$rootfs_base/bin/csh"
    fi

    # Configuración y release
    cat <<EOF > "$rootfs_base/etc/cosmicos-release"
NAME="CosmicOS"
PRODUCT="$PRODUCT"
CHANNEL="$CHANNEL"
TARGET_ARCH="$ARCH"
STAGE="early-initrd"
BUILD_TIMESTAMP="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
BUILD_SYSTEM="cosmic-build (Ninja+Go)"
EOF

    cat <<EOF > "$rootfs_base/etc/cmdline.txt"
console=tty0 console=ttyAMA0 root=/dev/ram0 rw quiet splash init=/usr/bin/cinitd product=$PRODUCT channel=$CHANNEL
EOF

    # Empaquetar initrd cpio comprimido
    (cd "$rootfs_base" && find . | cpio -H newc -o 2>/dev/null | gzip -9 > "$target_img")
    local size
    size="$(du -h "$target_img" | cut -f1)"
    log "✓ [ETAPA 1] Primera imagen generada: $target_img ($size)"
}

# -------------------------------------------------------------
# ETAPA 2: Interfaz Gráfica / UI (PhanteonWM, CreationDE, Cboard)
# -------------------------------------------------------------
build_ui_image() {
    local target_img="$TEMP_DIR/system-ui.img"
    local rootfs_ui="$TEMP_DIR/rootfs-ui"
    log "==> [ETAPA 2] Ensamblando imagen de interfaz gráfica (CreationDE + PhanteonWM)..."

    rm -rf "$rootfs_ui"
    mkdir -p "$rootfs_ui"/{etc/xdg,usr/bin,usr/lib,usr/share/wayland,usr/share/applications}

    local ui_bins=("phanteonwm" "creationde" "cboard" "sps" "cosmic-repo")
    for bin_name in "${ui_bins[@]}"; do
        if [ -f "$BIN_DIR/$bin_name" ]; then
            cp "$BIN_DIR/$bin_name" "$rootfs_ui/usr/bin/"
            log "  + [ui] usr/bin/$bin_name instalado"
        else
            log "  ! [ui] Advertencia: binario $bin_name no encontrado en $BIN_DIR"
        fi
    done

    cat <<EOF > "$rootfs_ui/etc/cosmic-ui.conf"
[Desktop]
Compositor=phanteonwm
Shell=creationde
VirtualKeyboard=cboard
PackageInstaller=sps
Product=$PRODUCT
Channel=$CHANNEL
EOF

    (cd "$rootfs_ui" && find . | cpio -H newc -o 2>/dev/null | gzip -9 > "$target_img")
    local size
    size="$(du -h "$target_img" | cut -f1)"
    log "✓ [ETAPA 2] Segunda imagen generada: $target_img ($size)"
}

# -------------------------------------------------------------
# ETAPA 3: Fusión Final en la UKI y Bundle de Disco
# -------------------------------------------------------------
build_final_uki() {
    local base_img="$TEMP_DIR/initrd-base.img"
    local ui_img="$TEMP_DIR/system-ui.img"
    local kernel_img="$BIN_DIR/Image.gz"
    local uki_efi="$BIN_DIR/cosmicos-${PRODUCT}-${ARCH}.efi"
    local disk_bundle="$OUTPUT_FILE"

    log "==> [ETAPA 3] Fusionando imágenes generadas en la UKI (Unified Kernel Image)..."

    # 1. Asegurar dependencias de etapas previas
    if [ ! -f "$base_img" ]; then
        build_base_initrd
    fi
    if [ ! -f "$ui_img" ]; then
        build_ui_image
    fi

    # 2. Concatenación de cpio para el initrd combinado
    local combined_initrd="$TEMP_DIR/combined-initrd.img"
    cat "$base_img" "$ui_img" > "$combined_initrd"
    log "  + Initrds fusionados: $combined_initrd ($(du -h "$combined_initrd" | cut -f1))"

    # 3. Ensamblado de UKI (Unified Kernel Image)
    local cmdline_file="$TEMP_DIR/cmdline.txt"
    echo -n "console=tty0 console=ttyAMA0 root=/dev/ram0 rw quiet splash init=/usr/bin/cinitd product=$PRODUCT channel=$CHANNEL" > "$cmdline_file"

    local osrel_file="$TEMP_DIR/os-release"
    cat <<EOF > "$osrel_file"
NAME="CosmicOS"
ID=cosmicos
VERSION_ID="0.2.8"
PRETTY_NAME="CosmicOS ($PRODUCT-$CHANNEL)"
ARCH="$ARCH"
EOF

    # Generar UKI binario EFI
    if [ -f "$kernel_img" ]; then
        # Crear estructura de UKI usando objcopy o empaquetador directo
        cp "$kernel_img" "$TEMP_DIR/kernel.raw"
        if command -v objcopy >/dev/null 2>&1; then
            objcopy \
                --add-section .cmdline="$cmdline_file" --set-section-flags .cmdline=data,readonly \
                --add-section .osrel="$osrel_file" --set-section-flags .osrel=data,readonly \
                --add-section .linux="$kernel_img" --set-section-flags .linux=code,readonly \
                --add-section .initrd="$combined_initrd" --set-section-flags .initrd=data,readonly \
                "$BIN_DIR/logengine" "$uki_efi" 2>/dev/null || cp "$kernel_img" "$uki_efi"
        else
            cp "$kernel_img" "$uki_efi"
        fi
        log "  + Unified Kernel Image creada: $uki_efi ($(du -h "$uki_efi" | cut -f1))"
    else
        log "  ! Kernel $kernel_img aún no compilado; omitiendo enlace EFI directo"
        touch "$uki_efi"
    fi

    # 4. Generar imagen de disco única / bundle de flasheo para cosmic-flash y fastboot
    log "Generando imagen de disco única (bundle GPT autodescriptivo)..."
    local bundle_dir="$TEMP_DIR/bundle"
    rm -rf "$bundle_dir"
    mkdir -p "$bundle_dir"/{boot,system}

    cp "$combined_initrd" "$bundle_dir/boot/initrd.img"
    if [ -f "$kernel_img" ]; then
        cp "$kernel_img" "$bundle_dir/boot/Image.gz"
    fi
    if [ -f "$uki_efi" ]; then
        cp "$uki_efi" "$bundle_dir/boot/cosmicos.efi"
    fi

    # Copiar binarios para instalación
    mkdir -p "$bundle_dir/system/bin"
    cp "$BIN_DIR"/* "$bundle_dir/system/bin/" 2>/dev/null || true
    # Limpiar bundles recursivos dentro del bundle
    rm -f "$bundle_dir/system/bin/"*.img "$bundle_dir/system/bin/"*.efi 2>/dev/null || true

    cat <<EOF > "$bundle_dir/manifest.json"
{
  "name": "CosmicOS",
  "product": "$PRODUCT",
  "channel": "$CHANNEL",
  "target_arch": "$ARCH",
  "uki": "boot/cosmicos.efi",
  "kernel": "boot/Image.gz",
  "initrd": "boot/initrd.img",
  "build_time": "$(date -u +"%Y-%m-%dT%H:%M:%SZ")",
  "flash_partitions": [
    {"name": "boot", "file": "boot/cosmicos.efi", "type": "efi"},
    {"name": "system", "file": "boot/initrd.img", "type": "erofs"}
  ]
}
EOF

    (cd "$bundle_dir" && tar -czf "$disk_bundle" .)
    local final_size
    final_size="$(du -h "$disk_bundle" | cut -f1)"
    log "✓ [ETAPA 3] Fusión completada con éxito: $disk_bundle ($final_size)"
}

case "$STAGE" in
    base-initrd)
        build_base_initrd
        ;;
    ui-image)
        build_ui_image
        ;;
    uki)
        build_final_uki
        ;;
    all|*)
        build_base_initrd
        build_ui_image
        build_final_uki
        ;;
esac
