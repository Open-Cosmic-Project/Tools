#!/usr/bin/env bash
# Firma index.json (y index.db.zst, si existe) con la clave del repositorio (OpenPGP, firma desasociada -> .sig).
# Debe ejecutarse en la máquina de CONFIANZA donde vive la clave (tu PC / YubiKey), NUNCA en la mirror.
# Uso:  repo-sign.sh <carpeta> <huella-de-la-clave-del-repositorio>
set -euo pipefail
[ "$#" -eq 2 ] || { sed -n '2,5p' "$0" >&2; exit 2; }
dir="$1" fpr="$2"
[ -f "$dir/index.json" ] || { echo "no hay $dir/index.json" >&2; exit 1; }
gpg --batch --yes --local-user "$fpr" --detach-sign --output "$dir/index.json.sig" "$dir/index.json"
echo "firmado: $dir/index.json.sig"
if [ -f "$dir/index.db.zst" ]; then
  gpg --batch --yes --local-user "$fpr" --detach-sign --output "$dir/index.db.zst.sig" "$dir/index.db.zst"
  echo "firmado: $dir/index.db.zst.sig"
fi
