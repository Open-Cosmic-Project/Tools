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
  echo "[$ts] $msg" >>"$PACKAGING_LOG"
  echo -e "\033[36m[EMPAQUETADOR]\033[0m $msg"
}

# -------------------------------------------------------------
# Runtime de glibc para el initrd (cargador dinámico + librerías)
# -------------------------------------------------------------
case "$ARCH" in
arm64)
  CROSS_PREFIX="aarch64-linux-gnu-"
  GLIBC_LIBDIR="${GLIBC_LIBDIR:-/usr/aarch64-linux-gnu/lib}"
  LOADER="ld-linux-aarch64.so.1"
  ;;
riscv64)
  CROSS_PREFIX="riscv64-linux-gnu-"
  GLIBC_LIBDIR="${GLIBC_LIBDIR:-/usr/riscv64-linux-gnu/lib}"
  LOADER="ld-linux-riscv64-lp64d.so.1"
  ;;
*)
  CROSS_PREFIX=""
  GLIBC_LIBDIR=""
  LOADER=""
  ;;
esac
RUNTIME_LIBS=("libc.so.6" "libm.so.6" "libgcc_s.so.1" "libstdc++.so.6")
source "$(dirname "${BASH_SOURCE[0]}")/needed_libs.sh"

# Copia al rootfs las entradas de terminfo que usamos (compiladas con `tic` del host).
# Fuentes: `infocmp -x` del host. Necesita ncurses (infocmp y tic) en la máquina de compilación.
install_terminfo() {
  local root="$1" dest="$1/usr/share/terminfo" t tmp
  if ! command -v infocmp >/dev/null 2>&1 || ! command -v tic >/dev/null 2>&1; then
    log "  ! [initrd] faltan infocmp/tic en el host: la imagen quedará SIN terminfo"
    return 0
  fi
  tmp="$(mktemp -d)"
  mkdir -p "$dest"
  for t in linux vt100 xterm xterm-256color xterm-kitty; do
    if infocmp -x "$t" >"$tmp/$t.src" 2>/dev/null && tic -x -o "$dest" "$tmp/$t.src" 2>/dev/null; then
      log "  + [initrd] terminfo $t"
    else
      log "  ! [initrd] terminfo $t no existe en el host (¿falta instalar kitty o ncurses-term?)"
    fi
  done
  rm -rf "$tmp"
}

install_runtime_libs() {
  local rootfs="$1" lib
  if [ -z "$LOADER" ] || [ ! -d "$GLIBC_LIBDIR" ]; then
    log "  ! [initrd] No hay glibc para $ARCH en '$GLIBC_LIBDIR'; los binarios dinámicos no arrancarán"
    return 0
  fi
  mkdir -p "$rootfs/usr/lib"
  ln -sfn usr/lib "$rootfs/lib"
  for lib in "$LOADER" "${RUNTIME_LIBS[@]}"; do
    if [ -e "$GLIBC_LIBDIR/$lib" ]; then
      cp -L "$GLIBC_LIBDIR/$lib" "$rootfs/usr/lib/$lib"
      log "  + [initrd] usr/lib/$lib instalado"
    else
      log "  ! [initrd] Falta $GLIBC_LIBDIR/$lib"
    fi
  done
}

# Avisa si algún binario del initrd pide una librería que no está en usr/lib
check_needed_libs() {
  local rootfs="$1" readelf="${CROSS_PREFIX}readelf" missing=0 f lib
  if ! command -v "$readelf" >/dev/null 2>&1; then
    log "  ! [initrd] $readelf no disponible; omito la verificación de dependencias"
    return 0
  fi
  for f in "$rootfs"/usr/bin/*; do
    { [ -f "$f" ] && [ ! -L "$f" ]; } || continue
    "$readelf" -h "$f" >/dev/null 2>&1 || continue # no es ELF
    while IFS= read -r lib; do
      if [ ! -e "$rootfs/usr/lib/$lib" ]; then
        log "  ! [initrd] $(basename "$f") necesita $lib y no está en usr/lib"
        missing=1
      fi
    done < <("$readelf" -d "$f" 2>/dev/null | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p')
  done
  if [ "$missing" -eq 0 ]; then
    log "  ✓ [initrd] dependencias dinámicas satisfechas"
  fi
  return 0
}

# Cadena de confianza de sudo: cprivd solo ejecuta binarios que sean de root y
# cuyos directorios (hasta /) sean de root y no escribibles por grupo/otros.
# Aquí se quita la escritura de grupo/otros según el umask de quien compila; el
# dueño root lo ponen `cpio -R 0:0` y `mkfs.erofs --all-root`.
normalize_perms() {
  local root="$1"
  chmod -R go-w "$root"
  chmod 0755 "$root"
  if [ -d "$root/tmp" ]; then chmod 1777 "$root/tmp"; fi
  if [ -d "$root/var/lib/cauthd" ]; then chmod 0700 "$root/var/lib/cauthd"; fi
}

# -------------------------------------------------------------
# ETAPA 1: Kernel + Base Initrd / Cmdline (CSH, Splash, CinitD)
# -------------------------------------------------------------
build_base_initrd() {
  local target_img="$TEMP_DIR/initrd-base.img"
  local rootfs_base="$TEMP_DIR/rootfs-base"
  log "==> [ETAPA 1] Ensamblando imagen de arranque temprano (Kernel + CSH + Initrd)..."

  rm -rf "$rootfs_base"
  mkdir -p "$rootfs_base"/{bin,sbin,etc,proc,sys,dev,boot,mnt,tmp,run,usr/bin,usr/lib,var/log,var/lib/cauthd,etc/sudo.d,etc/cinit.d,var/lib/sps/sync,var/cache/sps,usr/apps/tools,usr/apps/libs}
  chmod 0755 "$rootfs_base/var/lib/sps" "$rootfs_base/var/lib/sps/sync" "$rootfs_base/var/cache/sps"
  chmod 0755 "$rootfs_base/usr/apps" "$rootfs_base/usr/apps/tools" "$rootfs_base/usr/apps/libs"
  # identidad mínima: nombres de usuario/grupo para glibc y hostname
  mkdir -p "$rootfs_base/root" "$rootfs_base/etc"
  printf 'root:x:0:0:root:/root:/usr/bin/csh\n' >"$rootfs_base/etc/passwd"
  # `admin`: el grupo que la política de sudo (sudo.conf) deja elevar privilegios
  local admin_members="root" user_group=""
  # Usuario de desarrollo opcional: COSMIC_DEV_USER=<nombre> ./cosmic-build ...
  # cinitd lee /etc/cosmic/tty5.user y arranca la sesión de tty5 como ese usuario; root queda detrás de sudo
  # (el usuario entra en `admin`). Sin la variable la imagen es idéntica a la de antes. El home no se crea aquí:
  # el initrd se empaqueta con `-R 0:0` (todo root) y lo crea cinitd al arrancar, con el dueño correcto.
  if [ -n "${COSMIC_DEV_USER:-}" ]; then
    case "$COSMIC_DEV_USER" in
      root|admin|[!abcdefghijklmnopqrstuvwxyz_]*|*[!abcdefghijklmnopqrstuvwxyz0123456789_-]*)
        die "COSMIC_DEV_USER no válido: '$COSMIC_DEV_USER' (letras minúsculas, dígitos, _ y -; empieza por letra o _; ni root ni admin)" ;;
    esac
    [ "${#COSMIC_DEV_USER}" -le 32 ] || die "COSMIC_DEV_USER demasiado largo (máx. 32): '$COSMIC_DEV_USER'"
    printf '%s:x:1000:1000:%s:/home/%s:/usr/bin/csh\n' "$COSMIC_DEV_USER" "$COSMIC_DEV_USER" "$COSMIC_DEV_USER" \
      >>"$rootfs_base/etc/passwd"
    admin_members="root,$COSMIC_DEV_USER"
    user_group="$(printf '%s:x:1000:\n' "$COSMIC_DEV_USER")"
    mkdir -p "$rootfs_base/etc/cosmic"
    printf '%s\n' "$COSMIC_DEV_USER" >"$rootfs_base/etc/cosmic/tty5.user"
    log "  + [initrd] usuario de desarrollo '$COSMIC_DEV_USER' (uid 1000, grupo admin); tty5 correrá como él"
  fi
  printf 'root:x:0:\nadmin:x:10:%s\n' "$admin_members" >"$rootfs_base/etc/group"
  [ -z "$user_group" ] || printf '%s\n' "$user_group" >>"$rootfs_base/etc/group"
  printf 'cosmicos\n' >"$rootfs_base/etc/hostname"
  printf '%s\n' 'NAME="CosmicOS"' 'PRETTY_NAME="CosmicOS"' 'ID=cosmicos' 'VERSION_ID=0.1' >"$rootfs_base/etc/os-release"

  # Binarios esenciales del kernel / initrd temprano
  local base_bins=("cinitd" "kernel-root" "clauncher" "csh" "cosmic-splash" "corchd" "logengine" "cauthd" "cprivd" "cauth-pin" "sudo")
  for bin_name in "${base_bins[@]}"; do
    if [ -f "$BIN_DIR/$bin_name" ]; then
      cp "$BIN_DIR/$bin_name" "$rootfs_base/usr/bin/"
      log "  + [initrd] usr/bin/$bin_name instalado"
    else
      log "  ! [initrd] Advertencia: binario $bin_name no encontrado aún en $BIN_DIR"
    fi
  done
  # cshim: sps lo copia a /usr/apps/bin/<id> al instalar una tool
  if [ -f "$BIN_DIR/cshim" ]; then
    mkdir -p "$rootfs_base/usr/libexec/sps"
    cp "$BIN_DIR/cshim" "$rootfs_base/usr/libexec/sps/cshim"
    chmod 0755 "$rootfs_base/usr/libexec/sps/cshim"
    log "  + [initrd] usr/libexec/sps/cshim instalado"
  else
    log "  ! [initrd] Advertencia: cshim no encontrado en $BIN_DIR (las tools no tendrán acceso directo)"
  fi

  # Runtime de glibc (cargador dinámico + librerías) y verificación
  # coreutils (un binario + enlaces simbólicos), generado por build_gcu.sh
  local gcu_root="$TEMP_DIR/gcu/root"
  if [ -d "$gcu_root/usr/bin" ]; then
    cp -a "$gcu_root/usr/bin/." "$rootfs_base/usr/bin/"
    log "  + [initrd] coreutils ($(find "$gcu_root/usr/bin" -type l | wc -l) enlaces)"
  else
    log "  ! [initrd] sin coreutils: no existe $gcu_root (compila 'gcu' primero)"
  fi
  # Utilidades base de GNU (grep, sed, find, awk, tar, gzip, less...), generadas por toolchain/base.sh
  local base_root="$ROOT_DIR/toolchain/base-$ARCH"
  if [ -d "$base_root/usr/bin" ]; then
    cp -a "$base_root/usr/." "$rootfs_base/usr/"
    log "  + [initrd] utilidades base ($(find "$base_root/usr/bin" -type f | wc -l) binarios)"
  else
    log "  ! [initrd] sin utilidades base: ejecuta toolchain/base.sh (grep, sed, find... no estarán)"
  fi
  install_runtime_libs "$rootfs_base"
  check_needed_libs "$rootfs_base"

  # Política de sudo: debe ser de root y sin escritura para otros (cprivd lo exige)
  local sudo_conf="$ROOT_DIR/daemons/cprivd/data/sudo.conf"
  if [ -f "$sudo_conf" ]; then
    cp "$sudo_conf" "$rootfs_base/etc/sudo.d/sudo.conf"
    chmod 0644 "$rootfs_base/etc/sudo.d/sudo.conf"
    log "  + [initrd] etc/sudo.d/sudo.conf instalado"
  else
    log "  ! [initrd] falta $sudo_conf: sin política, sudo denegará todo"
  fi

  # terminfo: sin él, la edición de línea de csh no sabe borrar ni redibujar en pantalla
  install_terminfo "$rootfs_base"

  # Unidades de servicio de cinitd: <repo>/<componente>/data/cinit.d/*.toml -> /etc/cinit.d
  local unit_count=0 unit_file
  for unit_file in "$ROOT_DIR"/daemons/*/data/cinit.d/*.toml "$ROOT_DIR"/core/*/data/cinit.d/*.toml; do
    [ -f "$unit_file" ] || continue
    cp "$unit_file" "$rootfs_base/etc/cinit.d/$(basename "$unit_file")"
    chmod 0644 "$rootfs_base/etc/cinit.d/$(basename "$unit_file")"
    unit_count=$((unit_count + 1))
    log "  + [initrd] etc/cinit.d/$(basename "$unit_file")"
  done
  [ "$unit_count" -gt 0 ] || log "  ! [initrd] sin unidades de servicio: cinitd no arrancará ningún demonio"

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
  cat <<EOF >"$rootfs_base/etc/cosmicos-release"
NAME="CosmicOS"
PRODUCT="$PRODUCT"
CHANNEL="$CHANNEL"
TARGET_ARCH="$ARCH"
STAGE="early-initrd"
BUILD_TIMESTAMP="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
BUILD_SYSTEM="cosmic-build (Ninja+Go)"
EOF

  cat <<EOF >"$rootfs_base/etc/cmdline.txt"
console=tty0 console=ttyAMA0 root=/dev/ram0 rw quiet splash init=/usr/bin/cinitd product=$PRODUCT channel=$CHANNEL ip=dhcp
EOF

  normalize_perms "$rootfs_base"

  # Empaquetar initrd cpio comprimido (todo root:root: -R 0:0)
  (cd "$rootfs_base" && find . | cpio -H newc -o -R 0:0 2>/dev/null | gzip -9 >"$target_img")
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

  local ui_bins=("phanteonwm" "creationde" "cboard" "sps" "cosmic-repo" "cosmic-term")
  for bin_name in "${ui_bins[@]}"; do
    if [ -f "$BIN_DIR/$bin_name" ]; then
      cp "$BIN_DIR/$bin_name" "$rootfs_ui/usr/bin/"
      log "  + [ui] usr/bin/$bin_name instalado"
    else
      log "  ! [ui] Advertencia: binario $bin_name no encontrado en $BIN_DIR"
    fi
  done

  # diagnóstico opcional: gpu-probe (comprueba DRM/GBM/Vulkan dentro del sistema); no falla si no existe
  if [ -f "$BIN_DIR/gpu-probe" ]; then
    install -m 0755 "$BIN_DIR/gpu-probe" "$rootfs_ui/usr/bin/gpu-probe"
    log "  + [ui] usr/bin/gpu-probe instalado (diagnóstico)"
  fi
  # diagnóstico opcional: gpu-probe-wl (cliente Vulkan sobre Wayland; prueba de punta a punta el dmabuf con el compositor)
  if [ -f "$BIN_DIR/gpu-probe-wl" ]; then
    install -m 0755 "$BIN_DIR/gpu-probe-wl" "$rootfs_ui/usr/bin/gpu-probe-wl"
    log "  + [ui] usr/bin/gpu-probe-wl instalado (diagnóstico)"
  fi

  # fuentes del sistema: una subcarpeta por familia en toolchain/fonts/<familia>/ con los .ttf/.otf y su licencia.
  # Una familia SIN archivo de licencia al lado no entra a la imagen (no se redistribuye lo que no se puede justificar).
  local fonts_src="$ROOT_DIR/toolchain/fonts" fam_dir fam lic f nfonts=0
  if [ -d "$fonts_src" ]; then
    for fam_dir in "$fonts_src"/*/; do
      [ -d "$fam_dir" ] || continue
      fam="$(basename "$fam_dir")"
      lic="$(find "$fam_dir" -maxdepth 1 -type f \( -iname 'OFL*' -o -iname 'LICENSE*' -o -iname 'COPYING*' \) | head -n1)"
      if [ -z "$lic" ]; then
        log "  ! [ui] fuente '$fam' omitida: falta su licencia (OFL.txt/LICENSE) en $fam_dir"
        continue
      fi
      mkdir -p "$rootfs_ui/usr/share/fonts/cosmic/$fam" "$rootfs_ui/usr/share/licenses/$fam"
      while IFS= read -r f; do
        install -m 0644 "$f" "$rootfs_ui/usr/share/fonts/cosmic/$fam/"
        nfonts=$((nfonts + 1))
      done < <(find "$fam_dir" -maxdepth 1 -type f \( -iname '*.ttf' -o -iname '*.otf' \))
      install -m 0644 "$lic" "$rootfs_ui/usr/share/licenses/$fam/"
    done
    log "  + [ui] $nfonts archivos de fuente instalados en usr/share/fonts/cosmic"
  fi

  # sps-engine va en la MISMA etapa que sps (se actualizan juntos); engine.Locate() lo busca en /usr/libexec/sps
  if [ -f "$BIN_DIR/sps-engine" ]; then
    install -D -m 0755 "$BIN_DIR/sps-engine" "$rootfs_ui/usr/libexec/sps/sps-engine"
    log "  + [ui] usr/libexec/sps/sps-engine instalado (junto a sps)"
  else
    log "  ! [ui] ERROR: falta $BIN_DIR/sps-engine; sin el motor, sps no funciona"
    return 1
  fi
  # pila gráfica (Mesa/Vulkan) primero: sus dependencias se resuelven en la misma pasada que las de phanteonwm
  install_gpu_stack "$rootfs_ui"
  install_needed_libs "$rootfs_ui" "$TEMP_DIR/rootfs-base"
  install_xkb "$rootfs_ui"
  install_libinput_data "$rootfs_ui"
  install -D -m 0755 "$ROOT_DIR/tools/cosmic-build/ninja/cosmic-session-test" "$rootfs_ui/usr/bin/cosmic-session-test"

  cat <<EOF >"$rootfs_ui/etc/cosmic-ui.conf"
[Desktop]
Compositor=phanteonwm
Shell=creationde
VirtualKeyboard=cboard
PackageInstaller=sps
Product=$PRODUCT
Channel=$CHANNEL
EOF

  # --- sps: canal, mirrorlist y llaveros (SOLO claves públicas). Mirror: SPS_MIRROR=<url> al compilar la imagen ---
  install -d -m 0755 "$rootfs_ui/etc/sps.d/keys" "$rootfs_ui/etc/sps.d/repo-keys"
  printf '# generado por package_image.sh\nChannel = %s\nArch = %s\nRepos = main\n' "$CHANNEL" "$ARCH" > "$rootfs_ui/etc/sps.d/sps.conf"
  { printf "# servidores (se prueban en orden)\nServer = %s\n" "${SPS_MIRROR:-http://192.168.1.17:8080}"; [ -z "${SPS_MIRROR_EXTRA:-}" ] || printf "Server = %s\n" "$SPS_MIRROR_EXTRA"; } > "$rootfs_ui/etc/sps.d/mirrorlist"
  local sps_key sps_nrepo=0
  for sps_key in "$ROOT_DIR"/pkg/sps/keys/repo/*.asc; do
    [ -f "$sps_key" ] || continue
    if grep -q "BEGIN PGP PRIVATE KEY BLOCK" "$sps_key"; then echo "[EMPAQUETADOR] FATAL: $sps_key es una clave PRIVADA; no puede estar en pkg/sps/keys" >&2; exit 1; fi
    install -m 0644 "$sps_key" "$rootfs_ui/etc/sps.d/repo-keys/"; sps_nrepo=$((sps_nrepo + 1))
  done
  for sps_key in "$ROOT_DIR"/pkg/sps/keys/dev/*.asc; do
    [ -f "$sps_key" ] || continue
    if grep -q "BEGIN PGP PRIVATE KEY BLOCK" "$sps_key"; then echo "[EMPAQUETADOR] FATAL: $sps_key es una clave PRIVADA; no puede estar en pkg/sps/keys" >&2; exit 1; fi
    install -m 0644 "$sps_key" "$rootfs_ui/etc/sps.d/keys/"
  done
  if [ "$sps_nrepo" -gt 0 ]; then
    log "  + [sps] etc/sps.d (canal $CHANNEL, $sps_nrepo clave(s) de repositorio)"
  else
    log "  ! [sps] no hay clave del repositorio en pkg/sps/keys/repo/*.asc: 'sps -Sy' fallará"
  fi
  normalize_perms "$rootfs_ui"
  (cd "$rootfs_ui" && find . | cpio -H newc -o -R 0:0 2>/dev/null | gzip -9 >"$target_img")
  local size
  size="$(du -h "$target_img" | cut -f1)"
  log "✓ [ETAPA 2] Segunda imagen generada: $target_img ($size)"
}

# -------------------------------------------------------------
# ETAPA 3: Fusión Final en la UKI y Bundle de Disco
# -------------------------------------------------------------
# -------------------------------------------------------------
# Piezas de la ETAPA 3: UKI real (objcopy cruzado, sin Python) y disco GPT
# -------------------------------------------------------------
case "$ARCH" in
arm64)
  UKI_STUB_NAME="linuxaa64.efi.stub"
  EFI_BOOT_NAME="BOOTAA64.EFI"
  ;;
riscv64)
  UKI_STUB_NAME="linuxriscv64.efi.stub"
  EFI_BOOT_NAME="BOOTRISCV64.EFI"
  ;;
*)
  UKI_STUB_NAME="linuxx64.efi.stub"
  EFI_BOOT_NAME="BOOTX64.EFI"
  ;;
esac
UKI_STUB="${UKI_STUB:-$ROOT_DIR/toolchain/uki/$UKI_STUB_NAME}"

# Línea de comandos del kernel: en eventhorizon se deja el log completo
if [ "$CHANNEL" = "eventhorizon" ]; then
  KERNEL_CMDLINE_EXTRA="loglevel=7"
else
  KERNEL_CMDLINE_EXTRA="quiet splash"
fi

die() {
  log "✗ $1"
  exit 1
}

align_up() { echo $((($1 + $2 - 1) / $2 * $2)); }

# VMA final (VMA + tamaño) de la última sección de un PE; las nuevas secciones van después
pe_image_end() {
  local objdump="${CROSS_PREFIX}objdump" idx name size vma rest end max=0
  while read -r idx name size vma rest; do
    [[ "$idx" =~ ^[0-9]+$ ]] || continue
    end=$((0x$vma + 0x$size))
    if ((end > max)); then max=$end; fi
  done < <("$objdump" -h "$1")
  echo "$max"
}

# build_uki_efi <kernel Image sin comprimir> <initrd> <cmdline> <os-release> <salida.efi>
build_uki_efi() {
  local kernel="$1" initrd="$2" cmdline="$3" osrel="$4" out="$5"
  local objcopy="${CROSS_PREFIX}objcopy" objdump="${CROSS_PREFIX}objdump"
  local align=$((0x10000))

  if [ ! -f "$UKI_STUB" ]; then
    log "  ✗ Falta el stub EFI: $UKI_STUB"
    log "    Cópialo allí desde el paquete systemd de Arch Linux ARM (usr/lib/systemd/boot/efi/$UKI_STUB_NAME)"
    log "    o define UKI_STUB=/ruta/al/stub"
    exit 1
  fi
  command -v "$objcopy" >/dev/null 2>&1 || die "No se encontró $objcopy (binutils cruzado)"
  "$objdump" -i 2>/dev/null | grep -qi 'pei-' || die "$objdump no soporta PE (pei-*)"

  local v_osrel v_cmdline v_linux v_initrd
  v_osrel=$(align_up "$(pe_image_end "$UKI_STUB")" "$align")
  v_cmdline=$(align_up $((v_osrel + $(stat -c %s "$osrel"))) "$align")
  v_linux=$(align_up $((v_cmdline + $(stat -c %s "$cmdline"))) "$align")
  v_initrd=$(align_up $((v_linux + $(stat -c %s "$kernel"))) "$align")

  "$objcopy" \
    --add-section .osrel="$osrel" --change-section-vma .osrel="$(printf '0x%x' "$v_osrel")" \
    --add-section .cmdline="$cmdline" --change-section-vma .cmdline="$(printf '0x%x' "$v_cmdline")" \
    --add-section .linux="$kernel" --change-section-vma .linux="$(printf '0x%x' "$v_linux")" \
    --add-section .initrd="$initrd" --change-section-vma .initrd="$(printf '0x%x' "$v_initrd")" \
    "$UKI_STUB" "$out"

  local n
  n=$("$objdump" -h "$out" | grep -cE '[[:space:]]\.(osrel|cmdline|linux|initrd)[[:space:]]' || true)
  [ "$n" -eq 4 ] || die "La UKI generada no tiene las 4 secciones esperadas (tiene $n)"
}

# build_gpt_disk <uki.efi> <árbol system> <manifest.json> <salida.img>
build_gpt_disk() {
  local uki="$1" system_tree="$2" manifest="$3" out="$4"
  local mib=1048576 sect=512
  local erofs="$TEMP_DIR/system.erofs" esp="$TEMP_DIR/esp.img" disk="$TEMP_DIR/disk.img.tmp"

  for t in mkfs.erofs mkfs.vfat mcopy mmd sfdisk truncate; do
    command -v "$t" >/dev/null 2>&1 || die "Falta la herramienta '$t' (mkfs.erofs=erofs-utils, mkfs.vfat=dosfstools, mcopy/mmd=mtools, sfdisk=util-linux)"
  done

  # Partición system (EROFS), todo root:root (--all-root) y con compresión si se puede
  rm -f "$erofs"
  mkfs.erofs --all-root -zlz4hc "$erofs" "$system_tree" >/dev/null 2>&1 ||
    mkfs.erofs --all-root "$erofs" "$system_tree" >/dev/null 2>&1 ||
    mkfs.erofs "$erofs" "$system_tree" >/dev/null

  # Partición ESP (FAT32) con la UKI como arranque por defecto (ruta de medio extraíble)
  local esp_mb
  esp_mb=$((($(stat -c %s "$uki") * 12 / 10 + mib - 1) / mib + 16))
  if [ "$esp_mb" -lt 64 ]; then esp_mb=64; fi
  rm -f "$esp"
  truncate -s "${esp_mb}M" "$esp"
  mkfs.vfat -F 32 -n COSMICESP "$esp" >/dev/null
  mmd -i "$esp" ::/EFI ::/EFI/BOOT ::/cosmicos
  mcopy -i "$esp" "$uki" "::/EFI/BOOT/$EFI_BOOT_NAME"
  mcopy -i "$esp" "$manifest" ::/cosmicos/manifest.json

  # Disco GPT: [1 MiB libre][ESP][system][1 MiB para la GPT de respaldo]
  local esp_start=2048
  local esp_sectors=$((esp_mb * mib / sect))
  local sys_start=$((esp_start + esp_sectors))
  local sys_sectors=$(((($(stat -c %s "$erofs") + mib - 1) / mib) * mib / sect))
  local total_sectors=$((sys_start + sys_sectors + mib / sect))

  rm -f "$disk"
  truncate -s $((total_sectors * sect)) "$disk"
  sfdisk --quiet "$disk" <<EOF
label: gpt
unit: sectors

start=$esp_start, size=$esp_sectors, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="esp"
start=$sys_start, size=$sys_sectors, type=B921B045-1DF0-41C3-AF44-4C6F280D3FAE, name="system"
EOF
  dd if="$esp" of="$disk" bs=$sect seek=$esp_start conv=notrunc status=none
  dd if="$erofs" of="$disk" bs=$sect seek=$sys_start conv=notrunc status=none
  mv -f "$disk" "$out"
}

build_final_uki() {
  local base_img="$TEMP_DIR/initrd-base.img"
  local ui_img="$TEMP_DIR/system-ui.img"
  local kernel_gz="$BIN_DIR/Image.gz"
  local uki_efi="$BIN_DIR/cosmicos-${PRODUCT}-${ARCH}.efi"
  local disk_img="$OUTPUT_FILE"
  local legacy_bundle="${OUTPUT_FILE%.img}-bundle.tar.gz"

  log "==> [ETAPA 3] Fusionando imágenes generadas en la UKI (Unified Kernel Image)..."

  # 1. Asegurar dependencias de etapas previas
  if [ ! -f "$base_img" ]; then
    build_base_initrd
  fi
  if [ ! -f "$ui_img" ]; then
    build_ui_image
  fi
  [ -f "$kernel_gz" ] || die "Kernel $kernel_gz aún no compilado; no se puede generar la UKI"

  # 2. Concatenación de cpio para el initrd combinado
  local combined_initrd="$TEMP_DIR/combined-initrd.img"
  cat "$base_img" "$ui_img" >"$combined_initrd"
  log "  + Initrds fusionados: $combined_initrd ($(du -h "$combined_initrd" | cut -f1))"

  # 3. UKI real: el stub EFI + .osrel/.cmdline/.linux/.initrd (el kernel va SIN comprimir)
  local kernel_raw="$TEMP_DIR/Image"
  gzip -dc "$kernel_gz" >"$kernel_raw"

  local cmdline_file="$TEMP_DIR/cmdline.txt"
  echo -n "console=tty0 console=ttyAMA0 root=/dev/ram0 rw $KERNEL_CMDLINE_EXTRA init=/usr/bin/cinitd product=$PRODUCT channel=$CHANNEL ip=dhcp" >"$cmdline_file"

  local osrel_file="$TEMP_DIR/os-release"
  cat <<EOF >"$osrel_file"
NAME="CosmicOS"
ID=cosmicos
VERSION_ID="0.2.8"
PRETTY_NAME="CosmicOS ($PRODUCT-$CHANNEL)"
ARCH="$ARCH"
EOF

  build_uki_efi "$kernel_raw" "$combined_initrd" "$cmdline_file" "$osrel_file" "$uki_efi"
  log "  + Unified Kernel Image creada: $uki_efi ($(du -h "$uki_efi" | cut -f1))"

  # 4. Árbol de la partición system: base + UI
  local system_tree="$TEMP_DIR/rootfs-system" d
  rm -rf "$system_tree"
  mkdir -p "$system_tree"
  for d in "$TEMP_DIR/rootfs-base" "$TEMP_DIR/rootfs-ui"; do
    if [ -d "$d" ]; then
      cp -a "$d/." "$system_tree/"
    fi
  done

  normalize_perms "$system_tree"

  # 5. Manifiesto
  local manifest="$TEMP_DIR/manifest.json"
  cat <<EOF >"$manifest"
{
  "name": "CosmicOS",
  "product": "$PRODUCT",
  "channel": "$CHANNEL",
  "target_arch": "$ARCH",
  "uki": "EFI/BOOT/$EFI_BOOT_NAME",
  "build_time": "$(date -u +"%Y-%m-%dT%H:%M:%SZ")",
  "partitions": [
    {"name": "esp",    "fs": "vfat",  "contents": "EFI/BOOT/$EFI_BOOT_NAME (UKI), cosmicos/manifest.json"},
    {"name": "system", "fs": "erofs", "contents": "base + ui"}
  ]
}
EOF

  # 6. Imagen de disco única GPT (ESP + system), arrancable por UEFI
  log "Generando imagen de disco única (GPT: ESP + system)..."
  build_gpt_disk "$uki_efi" "$system_tree" "$manifest" "$disk_img"

  # 7. Paquete anterior (tar.gz) para las herramientas de flasheo que aún lo lean
  local bundle_dir="$TEMP_DIR/bundle"
  rm -rf "$bundle_dir"
  mkdir -p "$bundle_dir"/{boot,system/bin}
  cp "$combined_initrd" "$bundle_dir/boot/initrd.img"
  cp "$kernel_gz" "$bundle_dir/boot/Image.gz"
  cp "$uki_efi" "$bundle_dir/boot/cosmicos.efi"
  cp "$BIN_DIR"/* "$bundle_dir/system/bin/" 2>/dev/null || true
  rm -f "$bundle_dir/system/bin/"*.img "$bundle_dir/system/bin/"*.efi "$bundle_dir/system/bin/"*.tar.gz 2>/dev/null || true
  cp "$manifest" "$bundle_dir/manifest.json"
  (cd "$bundle_dir" && tar -czf "$legacy_bundle" .)

  log "✓ [ETAPA 3] Fusión completada con éxito: $disk_img ($(du -h "$disk_img" | cut -f1)); paquete anterior: $legacy_bundle"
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
all | *)
  build_base_initrd
  build_ui_image
  build_final_uki
  ;;
esac
