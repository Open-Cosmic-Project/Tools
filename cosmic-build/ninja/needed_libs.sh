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
