#!/usr/bin/env bash
# Prueba de repo-add.sh + repo-release.sh con PostgreSQL y claves DESECHABLES (no toca nada tuyo).
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
W="$(mktemp -d)"; chmod 755 "$W"
PGBIN="$(ls -d /usr/lib/postgresql/*/bin 2>/dev/null | tail -1 || true)"; [ -n "$PGBIN" ] || PGBIN="$(dirname "$(command -v initdb)")"
export PATH="$PGBIN:$PATH"
run_pg() { if [ "$(id -u)" = 0 ]; then runuser -u postgres -- "$@"; else "$@"; fi; }
cleanup() { run_pg pg_ctl -D "$W/pg" stop -m immediate >/dev/null 2>&1 || true; rm -rf "$W"; }
trap cleanup EXIT
[ "$(id -u)" = 0 ] && chown postgres "$W"
run_pg initdb -D "$W/pg" -A trust >/dev/null
run_pg pg_ctl -D "$W/pg" -o "-p 54330 -k $W -c listen_addresses=''" -l "$W/pg.log" -w start >/dev/null
export PGHOST="$W" PGPORT=54330 PGUSER="$(if [ "$(id -u)" = 0 ]; then echo postgres; else id -un; fi)" PGDATABASE=postgres
psql -X -q -v ON_ERROR_STOP=1 -f "$here/schema.sql"
export GNUPGHOME="$W/gnupg"; mkdir -m 700 "$GNUPGHOME"
mk() { gpg --batch --quiet --passphrase '' --quick-generate-key "$1" ed25519 sign 1y 2>/dev/null; gpg --batch --with-colons --list-keys "$1" | awk -F: '/^fpr:/{print $10; exit}'; }
REPO="$(mk 'Repo <repo@test>')"; DEV="$(mk 'Dev <dev@test>')"; DEV2="$(mk 'Otro <otro@test>')"
mkdir "$W/dev" "$W/pool"; gpg --batch --armor --export "$DEV" > "$W/dev/dev.asc"; gpg --batch --armor --export "$DEV2" > "$W/dev/otro.asc"
mkpkg() { # id version arch dev [tipo]  -> .sps real (tar+zstd con .SPS/manifest.json) y su firma
  local d="$W/src-$1-$2"; mkdir -p "$d/.SPS" "$d/bin"; echo "binario de $1" > "$d/bin/$1"
  printf '{"format":1,"id":"%s","version":"%s","arch":"%s","files":[]%s}' "$1" "$2" "$3" "${5:+,\"package_kind\":\"$5\"}" > "$d/.SPS/manifest.json"
  local f="$W/pool/$1-$2-$3.sps"; tar --zstd -cf "$f" -C "$d" .SPS bin
  gpg --batch --local-user "$4" --detach-sign --output "$f.sig" "$f"; echo "$f"
}
export PSQL="psql"
echo "== 1. registrar y publicar"
DEV_NAME="Dev de prueba" "$here/repo-add.sh" "$(mkpkg sps 0.2.0-etapa2 arm64 "$DEV")" eventhorizon main "$DEV"
"$here/repo-add.sh" "$(mkpkg hola 1.0 arm64 "$DEV")" eventhorizon main "$DEV"
"$here/repo-add.sh" "$(mkpkg fastfetch 2.0 arm64 "$DEV" tool)" eventhorizon main "$DEV"
"$here/repo-add.sh" "$(mkpkg libfoo 1.0 arm64 "$DEV" library)" eventhorizon main "$DEV"
mkdir -p "$W/mirror/pkg/eventhorizon/main/arm64"
"$here/repo-release.sh" eventhorizon main arm64 "$W/pool" "$REPO" "$W/dev" "$W/mirror" >/dev/null
ls "$W/mirror/pkg/eventhorizon/main/arm64/" "$W/mirror/pkg/eventhorizon/main/arm64/"{apps,tools,libs}
[ -f "$W/mirror/pkg/eventhorizon/main/arm64/tools/fastfetch-2.0-arm64.sps" ] && echo "ok  fastfetch (tool) quedó en tools/"
jq -r '.packages[] | "\(.name) \(.version) dev=\(.developer[0:8])"' "$W/mirror/pkg/eventhorizon/main/arm64/index.json"
m="$W/mirror/pkg/eventhorizon/main/arm64"
if [ -n "${SPS_ENGINE_BIN:-}" ]; then
  [ -s "$m/index.db.zst" ] && [ -s "$m/index.db.zst.sig" ] && echo "ok  index.db.zst y su firma publicados ($(stat -c %s "$m/index.db.zst") bytes)" || { echo "FALLO: falta index.db.zst(.sig) en la mirror"; exit 1; }
  mkdir "$W/rk"; gpg --batch --armor --export "$REPO" > "$W/rk/repo.asc"
  "$SPS_ENGINE_BIN" verify-repo --src "$m" --repo-keys "$W/rk" --keys "$W/dev" >/dev/null && echo "ok  el motor verifica el índice SQLite igual que el JSON"
  cp -r "$m" "$W/m-bad"; printf 'x' >> "$W/m-bad/index.db.zst"
  if "$SPS_ENGINE_BIN" verify-repo --src "$W/m-bad" --repo-keys "$W/rk" --keys "$W/dev" >/dev/null 2>&1; then echo "FALLO: aceptó un index.db.zst alterado"; exit 1; else echo "ok  rechazado -> index.db.zst alterado"; fi
fi

expect_fail() { local name="$1"; shift; if "$@" >"$W/o.txt" 2>&1; then echo "FALLO DE LA PRUEBA: '$name' debió rechazarse"; cat "$W/o.txt"; exit 1; else echo "ok  rechazado -> $name: $(grep -iE 'error|exception|ya |necesito|inválid|no ' "$W/o.txt" | tail -1)"; fi; }
echo "== 2. casos negativos"
expect_fail "misma versión dos veces (inmutable)" "$here/repo-add.sh" "$W/pool/hola-1.0-arm64.sps" eventhorizon main "$DEV"
expect_fail "otro desarrollador publica sobre un paquete existente" "$here/repo-add.sh" "$(mkpkg hola 1.1 arm64 "$DEV2")" eventhorizon main "$DEV2"
ALLOW_NEW_DEV=1 "$here/repo-add.sh" "$W/pool/hola-1.1-arm64.sps" eventhorizon main "$DEV2" >/dev/null && echo "ok  con ALLOW_NEW_DEV=1 (rotación) sí entra"
expect_fail "mismo paquete en otro repo" "$here/repo-add.sh" "$(mkpkg hola 1.2 arm64 "$DEV")" eventhorizon space "$DEV"
expect_fail "un paquete cambia de tipo (era app, ahora tool)" "$here/repo-add.sh" "$(mkpkg hola 1.4 arm64 "$DEV" tool)" eventhorizon main "$DEV"
expect_fail "tipo desconocido" "$here/repo-add.sh" "$(mkpkg raro2 1.0 arm64 "$DEV" widget)" eventhorizon main "$DEV"
expect_fail "sin firma" bash -c "head -c 100 /dev/urandom > '$W/pool/x-1-arm64.sps'; '$here/repo-add.sh' '$W/pool/x-1-arm64.sps' eventhorizon main $DEV"
expect_fail "arquitectura no publicable" "$here/repo-add.sh" "$(mkpkg raro 1.0 any "$DEV")" eventhorizon main "$DEV"
psql -X -q -c "update developers set status='cryo' where fingerprint='$DEV'"
expect_fail "desarrollador en criogenia" "$here/repo-add.sh" "$(mkpkg hola 1.3 arm64 "$DEV")" eventhorizon main "$DEV"
echo; echo "TODAS LAS PRUEBAS PASARON"
