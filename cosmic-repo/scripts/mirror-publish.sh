#!/usr/bin/env bash
# Publica una carpeta en la mirror, en DOS pasadas para que el índice nunca apunte a algo que no existe:
#   1) los archivos (.sps, .img, .efi, sus .sig)   2) al final, index.json / index.db.zst / manifest.json y sus .sig
# Uso:  mirror-publish.sh <destino> <pkg|os> <canal> <repo|producto> <arch> <carpeta-origen>
#   destino = usuario@host:/srv/sps   (o una ruta local para probar)
#   Ej.:  mirror-publish.sh spspub@192.168.1.17:/srv/sps pkg eventhorizon main arm64 ./out/repo/main
# PRUNE=1 borra del destino lo que ya no esté en el origen (por defecto NO borra nada).
set -euo pipefail
[ "$#" -eq 6 ] || { sed -n '2,8p' "$0" >&2; exit 2; }
dest="$1" kind="$2" channel="$3" name="$4" arch="$5" src="$6"
case "$kind" in pkg|os) ;; *) echo "tipo inválido '$kind' (pkg|os)" >&2; exit 2 ;; esac
for v in "$channel" "$name" "$arch"; do
  [[ "$v" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || { echo "nombre inválido '$v' (minúsculas, dígitos, . _ -)" >&2; exit 2; }
done
[ -d "$src" ] || { echo "no existe la carpeta $src" >&2; exit 1; }
target="$dest/$kind/$channel/$name/$arch/"
prune=()
[ "${PRUNE:-0}" = 1 ] && prune=(--delete-after)

echo "==> 1/2 archivos -> $target"
rsync -a --delay-updates --chmod=D755,F644 ${prune[@]+"${prune[@]}"} \
  --exclude='index.json*' --exclude='index.db.zst*' --exclude='manifest.json*' -v "$src"/ "$target"
echo "==> 2/2 índice y manifiesto (al final)"
rsync -a --delay-updates --chmod=D755,F644 \
  --include='index.json' --include='index.json.sig' --include='index.db.zst' --include='index.db.zst.sig' --include='manifest.json' --include='manifest.json.sig' \
  --exclude='*' -v "$src"/ "$target"
echo "listo."
