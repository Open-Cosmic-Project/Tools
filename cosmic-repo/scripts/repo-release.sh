#!/usr/bin/env bash
# Publicar un índice nuevo, de punta a punta, DESDE TU PC (la clave del repositorio nunca sale de aquí):
#   1) pide a PostgreSQL (por SSH) el índice y lo cruza con los archivos reales del pool   2) lo firma con la clave del repo
#   3) lo VERIFICA igual que lo hará el cliente   4) lo sube a la mirror (archivos primero, índice al final)
# Uso:  repo-release.sh <canal> <repo> <arch> <carpeta-pool> <huella-clave-repo> <carpeta-claves-dev> <destino>
#   destino = spspub@192.168.1.17:/srv/sps   (o una carpeta local para probar)
# Variables: PSQL="ssh spsrepo@192.168.1.17 psql -d sps"   VALID_HOURS=168   PRUNE=1 (borra de la mirror lo que ya no esté)
#            SPS_ENGINE_BIN=<ruta a sps-engine>   con él también se publica index.db.zst (el índice en SQLite + zstd);
#            sin él (y sin sps-engine en el PATH) se publica solo index.json y se avisa.
# El pool es una carpeta con <paquete>.sps y <paquete>.sps.sig de TODO lo publicado en ese canal/repo/arch.
set -euo pipefail
[ "$#" -eq 7 ] || { sed -n '2,10p' "$0" >&2; exit 2; }
channel="$1" repo="$2" arch="$3" pool="$4" fpr="$5" devkeys="$6" dest="$7"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
pub="$here/../mirror/mirror-publish.sh"; [ -x "$pub" ] || pub="$here/mirror-publish.sh"
[ -x "$pub" ] || { echo "no encuentro mirror-publish.sh" >&2; exit 1; }
[ -d "$devkeys" ] || { echo "no existe la carpeta de claves de desarrolladores $devkeys" >&2; exit 1; }
w="$(mktemp -d)"; trap 'rm -rf "$w"' EXIT
export PSQL="${PSQL:-psql}"

echo "== 1/4 exportar índice desde PostgreSQL y cruzar con $pool"
"$here/repo-export.sh" "$channel" "$repo" "$arch" "$pool" "$w/out" "${VALID_HOURS:-168}"
eng="${SPS_ENGINE_BIN:-$(command -v sps-engine || true)}"
if [ -n "$eng" ] && [ -x "$eng" ]; then
  echo "== 1b/4 índice SQLite (index.db.zst) con $eng"
  "$eng" make-db --src "$w/out/index.json" --out "$w/out/index.db.zst" --level 19
else
  echo "aviso: no encuentro sps-engine (SPS_ENGINE_BIN): se publica solo index.json, sin index.db.zst" >&2
  eng=""
fi
echo "== 2/4 firmar con la clave del repositorio ($fpr)"
"$here/repo-sign.sh" "$w/out" "$fpr"
echo "== 3/4 verificar como lo hará el cliente"
gpg --batch --armor --export "$fpr" > "$w/repo.asc"; [ -s "$w/repo.asc" ] || { echo "gpg no tiene la clave $fpr" >&2; exit 1; }
"$here/repo-verify.sh" "$w/out" "$w/repo.asc" "$devkeys"
if [ -n "$eng" ]; then
  mkdir -p "$w/rk"; cp "$w/repo.asc" "$w/rk/repo.asc"
  "$eng" verify-repo --src "$w/out" --repo-keys "$w/rk" --keys "$devkeys"   # también comprueba que index.db.zst == index.json
fi
echo "== 4/4 publicar en $dest"
"$pub" "$dest" pkg "$channel" "$repo" "$arch" "$w/out"
echo "publicado: $channel/$repo/$arch"
