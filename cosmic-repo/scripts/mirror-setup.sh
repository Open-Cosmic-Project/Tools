#!/bin/sh
# Monta la mirror en el servidor Alpine (ejecutar como root). Es idempotente.
#   sh mirror-setup.sh
# Variables: SPS_ROOT (por defecto /srv/sps), SPS_USER (spspub), CONF_DIR (/etc/nginx/http.d),
#            SKIP_SERVICES=1 (no instala paquetes ni toca servicios: para pruebas)
set -eu
SPS_ROOT="${SPS_ROOT:-/srv/sps}"
SPS_USER="${SPS_USER:-spspub}"
CONF_DIR="${CONF_DIR:-/etc/nginx/http.d}"
HERE="$(cd "$(dirname "$0")" && pwd)"
[ -f "$HERE/sps.conf" ] || { echo "falta $HERE/sps.conf" >&2; exit 1; }

if [ "${SKIP_SERVICES:-0}" != 1 ]; then
  [ "$(id -u)" -eq 0 ] || { echo "ejecuta como root" >&2; exit 1; }
  command -v apk >/dev/null 2>&1 || { echo "esto es para Alpine (apk)" >&2; exit 1; }
  apk add --no-cache nginx rsync openssh
  id "$SPS_USER" >/dev/null 2>&1 || adduser -D -s /bin/sh "$SPS_USER"
fi

# Árbol: pkg/<canal>/<repo>/<arch>/{apps,tools,libs}  y  os/<canal>/<producto>/<arch>
for ch in nebula pulsar quasar singularity eventhorizon; do
  for repo in main space mtl; do
    for arch in arm64 riscv64; do mkdir -p "$SPS_ROOT/pkg/$ch/$repo/$arch/apps" "$SPS_ROOT/pkg/$ch/$repo/$arch/tools" "$SPS_ROOT/pkg/$ch/$repo/$arch/libs"; done
  done
  for arch in arm64 riscv64; do mkdir -p "$SPS_ROOT/os/$ch/phone/$arch"; done
done
if [ "${SKIP_SERVICES:-0}" != 1 ]; then chown -R "$SPS_USER" "$SPS_ROOT"; fi
chmod -R u=rwX,go=rX "$SPS_ROOT"

mkdir -p "$CONF_DIR"
cp "$HERE/sps.conf" "$CONF_DIR/sps.conf"

if [ "${SKIP_SERVICES:-0}" != 1 ]; then
  nginx -t
  rc-update add nginx default >/dev/null 2>&1 || true
  rc-update add sshd default >/dev/null 2>&1 || true
  rc-service nginx restart
  rc-service sshd start 2>/dev/null || true
fi
echo "listo: $SPS_ROOT servido en :8080 (publica con mirror-publish.sh)"
