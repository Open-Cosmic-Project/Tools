#!/usr/bin/env bash
# Prueba de punta a punta con claves y base de datos DESECHABLES (no toca nada tuyo).
# Uso:  repo-demo.sh        (necesita postgresql, gpg, jq; si eres root usa el usuario "postgres" para initdb)
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
W="$(mktemp -d)"; chmod 755 "$W"
PGBIN="$(ls -d /usr/lib/postgresql/*/bin 2>/dev/null | tail -1 || true)"; [ -n "$PGBIN" ] || PGBIN="$(dirname "$(command -v initdb)")"
export PATH="$PGBIN:$PATH"
run_pg() { if [ "$(id -u)" = 0 ]; then runuser -u postgres -- "$@"; else "$@"; fi; }
cleanup() { run_pg pg_ctl -D "$W/pg" stop -m immediate >/dev/null 2>&1 || true; rm -rf "$W"; }
trap cleanup EXIT
[ "$(id -u)" = 0 ] && chown postgres "$W"

echo "== 1. PostgreSQL desechable"
run_pg initdb -D "$W/pg" -A trust >/dev/null
run_pg pg_ctl -D "$W/pg" -o "-p 54329 -k $W -c listen_addresses=''" -l "$W/pg.log" -w start >/dev/null
export PGHOST="$W" PGPORT=54329 PGUSER="$(if [ "$(id -u)" = 0 ]; then echo postgres; else id -un; fi)" PGDATABASE=postgres
psql -X -q -v ON_ERROR_STOP=1 -f "$here/schema.sql"
psql -X -q -v ON_ERROR_STOP=1 -f "$here/schema.sql"   # idempotente

echo "== 2. Claves (repo + 2 desarrolladores)"
export GNUPGHOME="$W/gnupg"; mkdir -m 700 "$GNUPGHOME"
mk() { gpg --batch --quiet --passphrase '' --quick-generate-key "$1" ed25519 sign 1y 2>/dev/null; gpg --batch --with-colons --list-keys "$1" | awk -F: '/^fpr:/{print $10; exit}'; }
REPO="$(mk 'CosmicOS Repo <repo@test>')"; DEV1="$(mk 'Dev Uno <uno@test>')"; DEV2="$(mk 'Dev Dos <dos@test>')"
mkdir -p "$W/pub"; gpg --batch --armor --export "$REPO" > "$W/repo.asc"
gpg --batch --armor --export "$DEV1" > "$W/pub/uno.asc"; gpg --batch --armor --export "$DEV2" > "$W/pub/dos.asc"

echo "== 3. Paquetes de mentira firmados por su desarrollador"
mkdir "$W/pool"
mkpkg() { # nombre version dev [tipo=app]
  local f="$1-$2-arm64.sps"; head -c 4096 /dev/urandom > "$W/pool/$f"
  gpg --batch --local-user "$3" --detach-sign --output "$W/pool/$f.sig" "$W/pool/$f"
  local sh mh; sh="$(sha256sum "$W/pool/$f" | cut -d' ' -f1)"; mh="$(echo "manifest-$1" | sha256sum | cut -d' ' -f1)"
  psql -X -q -v ON_ERROR_STOP=1 -c "insert into packages(name,repo,tag,package_kind) values ('$1','main','app','${4:-app}') on conflict do nothing" \
    -c "insert into package_versions(package_id,developer_id,version,channel,arch,filename,size_bytes,sha256,manifest_sha256,published)
        select p.id,d.id,'$2','nebula','arm64','$f',4096,'$sh','$mh',true from packages p, developers d where p.name='$1' and d.fingerprint='$3'"
}
psql -X -q -c "insert into developers(name,fingerprint) values ('Dev Uno','$DEV1'),('Dev Dos','$DEV2')"
mkpkg hola 1.0 "$DEV1"; mkpkg adios 2.1 "$DEV2"; mkpkg herr 3.0 "$DEV1" tool; mkpkg biblio 0.9 "$DEV2" library

echo "== 4. Exportar + firmar + verificar (camino feliz)"
"$here/repo-export.sh" nebula main arm64 "$W/pool" "$W/out"
"$here/repo-sign.sh" "$W/out" "$REPO"
"$here/repo-verify.sh" "$W/out" "$W/repo.asc" "$W/pub"

expect_fail() { local name="$1"; shift; if "$@" >"$W/o.txt" 2>&1; then echo "FALLO DE LA PRUEBA: '$name' debió rechazarse"; cat "$W/o.txt"; exit 1; else echo "ok  rechazado -> $name: $(tail -1 "$W/o.txt")"; fi; }
V() { "$here/repo-verify.sh" "$1" "$W/repo.asc" "$W/pub"; }

[ -f "$W/out/tools/herr-3.0-arm64.sps" ] && [ -f "$W/out/libs/biblio-0.9-arm64.sps" ] && [ -f "$W/out/apps/hola-1.0-arm64.sps" ] && echo "ok  cada tipo en su carpeta (apps/ tools/ libs/)"

echo "== 5. Casos negativos"
cp -r "$W/out" "$W/t1"; printf 'x' >> "$W/t1/apps/hola-1.0-arm64.sps";            expect_fail "paquete alterado" V "$W/t1"
cp -r "$W/out" "$W/t2"; sed -i 's/"hola"/"hOla"/' "$W/t2/index.json";        expect_fail "índice alterado" V "$W/t2"
expect_fail "índice caducado" env NOW=$(( $(date +%s) + 10*24*3600 )) "$here/repo-verify.sh" "$W/out" "$W/repo.asc" "$W/pub"
cp -r "$W/out" "$W/t3"; cp "$W/pool/adios-2.1-arm64.sps.sig" "$W/t3/apps/hola-1.0-arm64.sps.sig"
                                                                              expect_fail "firma de otro desarrollador" V "$W/t3"
mkdir "$W/pub2"; cp "$W/pub/dos.asc" "$W/pub2/"
expect_fail "clave del desarrollador desconocida" "$here/repo-verify.sh" "$W/out" "$W/repo.asc" "$W/pub2"
expect_fail "índice firmado por clave de desarrollador" bash -c "cp -r '$W/out' '$W/t4'; gpg --batch --yes --local-user $DEV1 --detach-sign --output '$W/t4/index.json.sig' '$W/t4/index.json'; '$here/repo-verify.sh' '$W/t4' '$W/repo.asc' '$W/pub'"
cp -r "$W/out" "$W/t5"; mv "$W/t5/tools/herr-3.0-arm64.sps" "$W/t5/tools/herr-3.0-arm64.sps.x"; mkdir -p "$W/t5/apps"; mv "$W/t5/tools/herr-3.0-arm64.sps.x" "$W/t5/apps/herr-3.0-arm64.sps"; mv "$W/t5/tools/herr-3.0-arm64.sps.sig" "$W/t5/apps/"
expect_fail "tool puesta en la carpeta apps/" V "$W/t5"
cp -r "$W/out" "$W/t6"; jq '.format=1' "$W/t6/index.json" > "$W/t6/i" && mv "$W/t6/i" "$W/t6/index.json"; expect_fail "índice con formato viejo (la firma ya no vale)" V "$W/t6"
psql -X -q -c "update developers set status='cryo' where fingerprint='$DEV1'"
"$here/repo-export.sh" nebula main arm64 "$W/pool" "$W/out2"; "$here/repo-sign.sh" "$W/out2" "$REPO"
expect_fail "desarrollador en criogenia" V "$W/out2"
psql -X -q -c "update package_versions set size_bytes=5 where filename like 'hola%'"
expect_fail "la base no coincide con el archivo (export)" "$here/repo-export.sh" nebula main arm64 "$W/pool" "$W/out3"
echo; echo "TODAS LAS PRUEBAS PASARON"
