#!/usr/bin/env bash
# Registra un .sps YA FIRMADO (<archivo>.sps.sig al lado) en el catálogo PostgreSQL de la mirror.
# Calcula tamaño, SHA-256 del paquete y SHA-256 de su .SPS/manifest.json; nombre, versión y arquitectura salen del propio manifiesto.
# Uso:  repo-add.sh <archivo.sps> <canal> <repo> <huella-del-desarrollador>
# Variables:
#   PSQL="ssh spsrepo@192.168.1.17 psql -d sps"   (cómo llegar a PostgreSQL; por defecto "psql" local)
#   DEV_NAME="Nombre"      nombre del desarrollador si la huella aún no está en el catálogo
#   (el tipo app|tool|library sale del package_kind del manifiesto; sin él, app; las dependencias, de `dependencies`)
#   TAG=app                clase de app (system | bancario | app ...)
#   PUBLISH=1              1 = visible en el índice; 0 = registrado pero sin publicar
#   ALLOW_NEW_DEV=1        permite que OTRO desarrollador publique una versión de un paquete existente (rotación de clave tras criogenia)
set -euo pipefail
[ "$#" -eq 4 ] || { sed -n '2,12p' "$0" >&2; exit 2; }
f="$1" channel="$2" repo="$3" fpr="${4^^}"
PSQL="${PSQL:-psql}"; TAG="${TAG:-app}"; PUBLISH="${PUBLISH:-1}"; ALLOW_NEW_DEV="${ALLOW_NEW_DEV:-0}"
DEV_NAME="${DEV_NAME:-dev-${fpr:0:16}}"
for c in tar zstd jq sha256sum; do command -v "$c" >/dev/null || { echo "falta $c" >&2; exit 1; }; done
[ -f "$f" ] && [ -f "$f.sig" ] || { echo "necesito $f y $f.sig" >&2; exit 1; }
fn="$(basename "$f")"
[[ "$fn" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*\.sps$ ]] || { echo "nombre de archivo no válido: $fn" >&2; exit 2; }
for v in "$channel" "$repo" "$TAG"; do [[ "$v" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || { echo "valor inválido '$v'" >&2; exit 2; }; done
[[ "$fpr" =~ ^([0-9A-F]{40}|[0-9A-F]{64})$ ]] || { echo "huella inválida (40 o 64 hex)" >&2; exit 2; }
[[ "$DEV_NAME" =~ ^[A-Za-z0-9\ ._@\<\>-]+$ ]] || { echo "DEV_NAME con caracteres no permitidos" >&2; exit 2; }
[[ "$PUBLISH" =~ ^[01]$ ]] || { echo "PUBLISH debe ser 0 o 1" >&2; exit 2; }

mf="$(tar --zstd -xOf "$f" .SPS/manifest.json 2>/dev/null || tar --zstd -xOf "$f" ./.SPS/manifest.json)"
[ -n "$mf" ] || { echo "$fn no trae .SPS/manifest.json" >&2; exit 1; }
kind="$(jq -er '.package_kind // "app"' <<<"$mf")"
case "$kind" in app|tool|library) ;; *) echo "tipo de paquete '$kind' no válido (app|tool|library)" >&2; exit 1 ;; esac
name="$(jq -er '.id' <<<"$mf")"; version="$(jq -er '.version' <<<"$mf")"; arch="$(jq -er '.arch' <<<"$mf")"
[[ "$name" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || { echo "id '$name' no cabe en el catálogo (a-z 0-9 . _ -)" >&2; exit 1; }
[[ "$version" =~ ^[0-9][A-Za-z0-9._~-]*$ ]] || { echo "versión '$version' no válida" >&2; exit 1; }
case "$arch" in arm64|riscv64|x86_64) ;; *) echo "arquitectura '$arch' no publicable (arm64|riscv64|x86_64)" >&2; exit 1 ;; esac
# Dependencias: se copian TAL CUAL del manifiesto, pero solo si cumplen la gramática del motor (nombre, nombre>=v o nombre<v).
# Esa validación estricta es también lo que permite interpolarlas en el SQL de abajo sin riesgo de inyección.
deps="$(jq -c '.dependencies // []' <<<"$mf")"
jq -e 'type == "array" and length <= 64 and all(.[]; type == "string" and length <= 160 and test("^[a-z0-9][a-z0-9._+-]*((>=|<)[0-9][A-Za-z0-9._+~-]*)?$"))' <<<"$deps" >/dev/null \
  || { echo "dependencias no válidas en el manifiesto de $fn: $deps" >&2; exit 1; }
size="$(stat -c %s "$f")"; sha="$(sha256sum "$f" | cut -d' ' -f1)"
msha="$( (tar --zstd -xOf "$f" .SPS/manifest.json 2>/dev/null || tar --zstd -xOf "$f" ./.SPS/manifest.json) | sha256sum | cut -d' ' -f1)"
pub=false; [ "$PUBLISH" = 1 ] && pub=true

$PSQL -X -q -v ON_ERROR_STOP=1 <<SQL
begin;
insert into developers(name, fingerprint) values ('$DEV_NAME', '$fpr') on conflict (fingerprint) do nothing;
insert into packages(name, repo, tag, package_kind) values ('$name', '$repo', '$TAG', '$kind') on conflict (name) do nothing;
do \$\$
declare dev developers%rowtype; pk packages%rowtype;
begin
  select * into dev from developers where fingerprint = '$fpr';
  if dev.status <> 'active' then raise exception 'el desarrollador % está en estado %: no puede publicar', dev.fingerprint, dev.status; end if;
  select * into pk from packages where name = '$name';
  if pk.repo <> '$repo' then raise exception 'el paquete $name ya existe en el repo %, no en $repo', pk.repo; end if;
  if pk.package_kind <> '$kind' then raise exception 'el paquete $name es de tipo %, no $kind: un paquete no cambia de tipo (elimínalo del catálogo antes)', pk.package_kind; end if;
  if '$ALLOW_NEW_DEV' <> '1' and exists (select 1 from package_versions where package_id = pk.id and developer_id <> dev.id) then
    raise exception 'el paquete $name ya tiene versiones de OTRO desarrollador; si es una rotación de clave legítima usa ALLOW_NEW_DEV=1';
  end if;
  insert into package_versions(package_id, developer_id, version, channel, arch, filename, size_bytes, sha256, manifest_sha256, published, dependencies)
  values (pk.id, dev.id, '$version', '$channel', '$arch', '$fn', $size, '$sha', '$msha', $pub, '$deps'::jsonb);
end \$\$;
commit;
SQL
echo "registrado: $name $version [$kind] ($arch) -> $channel/$repo  publicado=$pub  sha256=${sha:0:16}…  dev=${fpr:0:16}…"
