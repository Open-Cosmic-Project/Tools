#!/usr/bin/env bash
# Verificador de REFERENCIA (para portar al cliente SPS en Go). Cadena completa:
#   1) firma del índice con la clave del repositorio   2) el índice no ha caducado
#   3) por paquete: tamaño y SHA-256   4) firma GPG del desarrollador, hecha por LA huella que dice el índice
#   5) esa huella no está en revoked_keys (criogenia/revocada)   6) formato 2: cada archivo está en la carpeta de su tipo (apps/ tools/ libs/)
# Uso:  repo-verify.sh <carpeta> <clave-publica-del-repo.asc> <carpeta-con-claves-publicas-de-desarrolladores>
# Necesita: gpg, jq y GNU date. NOW=<segundos-epoch> fuerza la fecha actual (para pruebas).
set -euo pipefail
[ "$#" -eq 3 ] || { sed -n '2,8p' "$0" >&2; exit 2; }
dir="$1" repokey="$2" devkeys="$3"
fail() { echo "RECHAZADO: $*" >&2; exit 1; }

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
mkdir -m 700 "$tmp/repo" "$tmp/dev"           # dos llaveros separados: una clave de desarrollador NO puede firmar el índice
GNUPGHOME="$tmp/repo" gpg --batch --quiet --import "$repokey" 2>/dev/null
for k in "$devkeys"/*.asc; do [ -f "$k" ] && GNUPGHOME="$tmp/dev" gpg --batch --quiet --import "$k" 2>/dev/null; done
repo_fpr="$(GNUPGHOME="$tmp/repo" gpg --batch --with-colons --list-keys 2>/dev/null | awk -F: '/^fpr:/{print $10; exit}')"
[ -n "$repo_fpr" ] || fail "no pude leer la clave del repositorio"

# imprime la huella PRIMARIA del firmante si la firma es válida y la clave no está caducada/revocada
sig_fpr() { # home firma datos
  local o; o="$(GNUPGHOME="$1" gpg --batch --status-fd 1 --verify "$2" "$3" 2>/dev/null)" || return 1
  if grep -qE '^\[GNUPG:\] (EXPKEYSIG|REVKEYSIG|EXPSIG|BADSIG|ERRSIG)' <<<"$o"; then return 1; fi
  awk '$2=="VALIDSIG"{print $NF; exit}' <<<"$o"
}

got="$(sig_fpr "$tmp/repo" "$dir/index.json.sig" "$dir/index.json")" || fail "firma del índice inválida"
[ "$got" = "$repo_fpr" ] || fail "el índice lo firmó $got, no la clave del repositorio"
echo "ok  firma del índice ($got)"

[ "$(jq -r '.format' "$dir/index.json")" = 2 ] || fail "formato de índice no admitido (se espera 2)"
now="${NOW:-$(date -u +%s)}"
exp="$(jq -r '.expires_at' "$dir/index.json")"
[ "$(date -u -d "$exp" +%s)" -gt "$now" ] || fail "el índice caducó el $exp"
echo "ok  vigente hasta $exp"

n=0
while IFS=$'\t' read -r file sha size dev kind; do
  case "$kind" in app) kdir=apps ;; tool) kdir=tools ;; library) kdir=libs ;; *) fail "$file: tipo de paquete desconocido '$kind'" ;; esac
  f="$dir/$kdir/$file"
  [ -f "$f" ] || fail "falta $kdir/$file"
  [ "$(stat -c %s "$f")" = "$size" ] || fail "tamaño de $file no coincide con el índice"
  [ "$(sha256sum "$f" | cut -d' ' -f1)" = "$sha" ] || fail "SHA-256 de $file no coincide con el índice"
  if jq -e --arg d "$dev" '.revoked_keys | index($d)' "$dir/index.json" >/dev/null; then fail "$file: la clave $dev está en cuarentena/revocada"; fi
  got="$(sig_fpr "$tmp/dev" "$f.sig" "$f")" || fail "$file: firma del desarrollador inválida"
  [ "$got" = "$dev" ] || fail "$file: lo firmó $got pero el índice dice $dev"
  echo "ok  $file (firmado por $dev)"
  n=$((n + 1))
done < <(jq -r '.packages[] | [.file, .sha256, .size, .developer, .package_kind] | @tsv' "$dir/index.json")
echo "TODO CORRECTO: $n paquete(s)"
