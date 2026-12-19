# needed_libs.sh — copia al rootfs las bibliotecas dinámicas (NEEDED) que le faltan, de forma
# transitiva (si libinput necesita libX, también se copia libX). Se hace "source" desde package_image.sh.
#
# Uso:  install_needed_libs <rootfs> [otro-rootfs-que-ya-tiene-libs ...]
# Busca en: $GLIBC_LIBDIR y en toolchain/sysroot-$ARCH/{lib,usr/lib,lib64} (hasta 2 niveles, por multiarch).
# Necesita: $ARCH, $ROOT_DIR, $CROSS_PREFIX, $GLIBC_LIBDIR y la función log (las define package_image.sh).
install_needed_libs() {
  local rootfs="$1"; shift
  local others=("$@")
  local readelf="${CROSS_PREFIX:-}readelf"
  command -v "$readelf" >/dev/null 2>&1 || { log "  ! [libs] $readelf no disponible; no resuelvo dependencias"; return 0; }

  local search=() d
  for d in "${GLIBC_LIBDIR:-}" "$ROOT_DIR/toolchain/sysroot-$ARCH/lib" "$ROOT_DIR/toolchain/sysroot-$ARCH/usr/lib" "$ROOT_DIR/toolchain/sysroot-$ARCH/lib64"; do
    [ -n "$d" ] && [ -d "$d" ] && search+=("$d")
  done

  mkdir -p "$rootfs/usr/lib"
  local pass changed f lib found o have
  local -A missing=()
  for pass in 1 2 3 4 5 6 7 8; do
    changed=0
    while IFS= read -r f; do
      "$readelf" -h "$f" >/dev/null 2>&1 || continue            # no es ELF
      while IFS= read -r lib; do
        have=0
        [ -e "$rootfs/usr/lib/$lib" ] && have=1
        if [ "$have" -eq 0 ]; then
          for o in "${others[@]+"${others[@]}"}"; do [ -e "$o/usr/lib/$lib" ] && have=1; done
        fi
        [ "$have" -eq 1 ] && continue
        found=""
        for d in "${search[@]+"${search[@]}"}"; do
          found="$(find "$d" -maxdepth 2 \( -type f -o -type l \) -name "$lib" 2>/dev/null | head -n1 || true)"
          [ -n "$found" ] && break
        done
        if [ -n "$found" ]; then
          cp -L "$found" "$rootfs/usr/lib/$lib"
          log "  + [libs] usr/lib/$lib  (de ${found#"$ROOT_DIR"/})"
          changed=1
        else
          missing["$lib"]=1
        fi
      done < <("$readelf" -d "$f" 2>/dev/null | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p')
    done < <(find "$rootfs/usr/bin" "$rootfs/usr/lib" "$rootfs/usr/libexec" -type f 2>/dev/null)
    [ "$changed" -eq 1 ] || break
  done
  for lib in "${!missing[@]}"; do
    [ -e "$rootfs/usr/lib/$lib" ] || log "  ! [libs] no encuentro $lib en glibc ni en el sysroot"
  done
  return 0
}

# install_xkb <rootfs> — datos de teclado para libxkbcommon (xkeyboard-config) en /usr/share/X11/xkb.
# Sin ellos phanteonwm hace panic con "BadKeymap". Se copian del host (como terminfo); se omiten
# geometry/ y los .xml/.lst (solo sirven a herramientas gráficas) para ahorrar espacio.
# Origen: $XKB_SRC (por defecto /usr/share/X11/xkb).
install_xkb() {
  local root="$1" src="${XKB_SRC:-/usr/share/X11/xkb}" dest="$1/usr/share/X11/xkb" d
  if [ ! -f "$src/rules/evdev" ]; then
    log "  ! [xkb] no hay $src/rules/evdev en el host (instala xkeyboard-config o define XKB_SRC): la imagen quedará SIN teclado XKB"
    return 0
  fi
  rm -rf "$dest"; mkdir -p "$dest/rules"
  for d in keycodes types compat symbols; do
    if [ -d "$src/$d" ]; then cp -a "$src/$d" "$dest/$d"; else log "  ! [xkb] falta $src/$d"; fi
  done
  cp -a "$src/rules/evdev" "$src/rules/base" "$dest/rules/" 2>/dev/null || cp -a "$src/rules/evdev" "$dest/rules/"
  log "  + [xkb] usr/share/X11/xkb ($(du -sh "$dest" | cut -f1))"
}

# install_libinput_data <rootfs> — archivos de "quirks" de libinput (/usr/share/libinput/*.quirks).
# Sin ellos libinput avisa "failed to load the device quirks" y trata mal algunos dispositivos.
# Se toman de lo que instaló toolchain/sysroot.sh en toolchain/sysroot-$ARCH.
install_libinput_data() {
  local root="$1" sr="$ROOT_DIR/toolchain/sysroot-$ARCH" src="" d
  for d in "$sr/usr/share/libinput" "$sr/share/libinput"; do
    if compgen -G "$d/*.quirks" >/dev/null; then src="$d"; break; fi
  done
  if [ -z "$src" ]; then
    log "  ! [libinput] no hay *.quirks en $sr/usr/share/libinput: libinput avisará y irá sin quirks"
    return 0
  fi
  mkdir -p "$root/usr/share/libinput"
  cp -a "$src"/*.quirks "$root/usr/share/libinput/"
  log "  + [libinput] usr/share/libinput ($(ls "$root/usr/share/libinput" | wc -l) archivos .quirks)"
}

# install_gpu_stack <rootfs> — pila gráfica (Vulkan loader + Mesa virtio/virgl + GBM/EGL/GLES) que
# toolchain/sysroot-gpu.sh dejó en toolchain/sysroot-$ARCH (prefijo /usr, libdir lib). Va DENTRO de la imagen.
# Mesa carga por dlopen (no aparecen como NEEDED): ICD de Vulkan, módulos gbm/ y dri/; por eso se copian
# (y libwayland-client, que el Vulkan-Loader abre con dlopen al crear una superficie Wayland: sin ella los clientes
# Vulkan no pueden presentar en PhanteonWM aunque todo lo demás esté; y libxkbcommon.so.0, que winit/iced abren con dlopen)
# por nombre y luego install_needed_libs resuelve lo que ellos necesitan (libz, libexpat, glibc...).
# Sin la marca .cosmic-prepared-gpu no hace nada (imagen sin pila gráfica, como antes).
install_gpu_stack() {
  local root="$1" sr="$ROOT_DIR/toolchain/sysroot-$ARCH" n=0 f d
  if [ ! -e "$sr/.cosmic-prepared-gpu" ]; then
    log "  ! [gpu] sin $sr/.cosmic-prepared-gpu: la imagen irá SIN Mesa/Vulkan (compila con -gpu on o 'prepare-gpu')"
    return 0
  fi
  mkdir -p "$root/usr/lib" "$root/usr/share/vulkan/icd.d"
  # bibliotecas (conservando enlaces .so -> .so.N como archivos reales vía cp -L solo en el nombre pedido)
  for f in "$sr"/usr/lib/libvulkan*.so* "$sr"/usr/lib/libgallium*.so* "$sr"/usr/lib/libEGL*.so* \
           "$sr"/usr/lib/libGLESv2*.so* "$sr"/usr/lib/libgbm*.so* "$sr"/usr/lib/libglapi*.so* \
           "$sr"/usr/lib/libz.so.1 "$sr"/usr/lib/libexpat.so.1 \
           "$sr"/usr/lib/libxkbcommon.so* \
           "$sr"/usr/lib/libwayland-client.so* "$sr"/usr/lib/libwayland-server.so* "$sr"/usr/lib/libwayland-egl.so* \
           "$sr"/usr/lib/libffi.so.[0-9]*; do
    [ -e "$f" ] || continue
    [ -L "$f" ] && case "$f" in *.so) continue ;; esac   # enlaces de desarrollo (libX.so) no hacen falta
    # un archivo real con nombre versionado completo se omite si un enlace .so.N ya lo resuelve (evita duplicar)
    if [ ! -L "$f" ]; then
      local l dup=0
      for l in "$(dirname "$f")"/*; do [ -L "$l" ] && [ "$(readlink -f "$l")" = "$(readlink -f "$f")" ] && case "$l" in *.so.[0-9]*) dup=1 ;; esac; done
      [ "$dup" -eq 1 ] && continue
    fi
    cp -aL "$f" "$root/usr/lib/$(basename "$f")"
    n=$((n + 1))
  done
  # módulos dlopen: gbm/ (dri_gbm.so) y dri/ si existe
  for d in gbm dri; do
    if [ -d "$sr/usr/lib/$d" ]; then
      rm -rf "$root/usr/lib/$d"; cp -aL "$sr/usr/lib/$d" "$root/usr/lib/$d"
      log "  + [gpu] usr/lib/$d/ ($(ls "$root/usr/lib/$d" | wc -l) módulos)"
    fi
  done
  # ICD de Vulkan (JSON) y configuración de drivers de Mesa
  if compgen -G "$sr/usr/share/vulkan/icd.d/*.json" >/dev/null; then
    cp -a "$sr"/usr/share/vulkan/icd.d/*.json "$root/usr/share/vulkan/icd.d/"
    log "  + [gpu] usr/share/vulkan/icd.d ($(ls "$root/usr/share/vulkan/icd.d" | tr '\n' ' '))"
  else
    log "  ! [gpu] no hay ICD JSON en $sr/usr/share/vulkan/icd.d: Vulkan no encontrará drivers"
  fi
  if [ -d "$sr/usr/share/drirc.d" ]; then
    mkdir -p "$root/usr/share/drirc.d"; cp -a "$sr"/usr/share/drirc.d/. "$root/usr/share/drirc.d/"
  fi
  # quitar símbolos de depuración (libgallium pasa de ~19 MB a bastante menos); solo lo copiado aquí
  local strip="${CROSS_PREFIX:-}strip" before after
  if command -v "$strip" >/dev/null 2>&1; then
    before=$(du -sk "$root/usr/lib" | cut -f1)
    for f in "$root"/usr/lib/libvulkan*.so* "$root"/usr/lib/libgallium*.so* "$root"/usr/lib/libEGL*.so* \
             "$root"/usr/lib/libGLESv2*.so* "$root"/usr/lib/libgbm*.so* "$root"/usr/lib/gbm/*.so "$root"/usr/lib/dri/*.so \
             "$root"/usr/lib/libwayland-*.so* "$root"/usr/lib/libffi.so* "$root"/usr/lib/libxkbcommon.so*; do
      [ -f "$f" ] && "$strip" --strip-unneeded "$f" 2>/dev/null || true
    done
    after=$(du -sk "$root/usr/lib" | cut -f1)
    log "  + [gpu] strip: usr/lib ${before} KiB -> ${after} KiB"
  else
    log "  ! [gpu] $strip no disponible: las bibliotecas van sin recortar"
  fi
  log "  + [gpu] $n bibliotecas Mesa/Vulkan copiadas a usr/lib"
  # el ICD apunta a libvulkan_virtio.so: debe existir (si no, vulkaninfo no ve ningún dispositivo)
  [ -e "$root/usr/lib/libwayland-client.so.0" ] || log "  ! [gpu] falta usr/lib/libwayland-client.so.0 (¿sysroot-gpu.sh v4 sin Wayland? los clientes Vulkan no podrán presentar)"
  [ -e "$root/usr/lib/libvulkan_virtio.so" ] || log "  ! [gpu] falta usr/lib/libvulkan_virtio.so (¿Mesa sin -Dvulkan-drivers=virtio?)"
}
