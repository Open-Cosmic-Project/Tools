#!/bin/sh
# Prepara PostgreSQL en la mirror (Alpine). Ejecutar como root, una vez (es idempotente):   sh repo-server-setup.sh
#  - PostgreSQL SIN red (solo socket Unix) y con autenticación "peer": solo el usuario del sistema "spsrepo" toca el catálogo.
#  - "spsrepo" entra solo por SSH con clave (la tuya). "spspub" (el que publica con rsync) y nginx NO pueden leer ni escribir la base.
# Después, desde tu PC:   ssh-copy-id -i ~/.ssh/<tu-clave>.pub spsrepo@192.168.1.17
set -eu
[ "$(id -u)" -eq 0 ] || { echo "ejecuta como root" >&2; exit 1; }
command -v apk >/dev/null 2>&1 || { echo "esto es para Alpine (apk)" >&2; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"; [ -f "$HERE/schema.sql" ] || { echo "falta $HERE/schema.sql" >&2; exit 1; }

apk add --no-cache postgresql postgresql-client
if ! id spsrepo >/dev/null 2>&1; then
  adduser -D -s /bin/sh spsrepo
  # Alpine bloquea las cuentas sin contraseña y sshd las rechaza aunque lleven clave: se pone una aleatoria (el login por contraseña sigue desactivado si tu sshd es solo-clave)
  echo "spsrepo:$(head -c 32 /dev/urandom | base64 | tr -d '\n')" | chpasswd
fi
install -d -m 700 -o spsrepo -g spsrepo /home/spsrepo/.ssh
touch /home/spsrepo/.ssh/authorized_keys; chown spsrepo:spsrepo /home/spsrepo/.ssh/authorized_keys; chmod 600 /home/spsrepo/.ssh/authorized_keys

# clúster (el script de OpenRC de Alpine trae "setup")
if [ -z "$(ls -A /var/lib/postgresql/*/data 2>/dev/null || true)" ]; then rc-service postgresql setup; fi
DATA="$(ls -d /var/lib/postgresql/*/data | head -1)"
cp -n "$DATA/pg_hba.conf" "$DATA/pg_hba.conf.orig" 2>/dev/null || true
cat > "$DATA/pg_hba.conf" <<HBA
# Solo socket Unix, autenticación peer. Nada de TCP.
local   all   postgres            peer
local   sps   spsrepo             peer
HBA
chown postgres:postgres "$DATA/pg_hba.conf"; chmod 600 "$DATA/pg_hba.conf"
sed -i "/^#\?listen_addresses/d" "$DATA/postgresql.conf"
echo "listen_addresses = ''" >> "$DATA/postgresql.conf"
rc-update add postgresql default >/dev/null 2>&1 || true
rc-service postgresql restart

su postgres -c "psql -X -At -c \"select 1 from pg_roles where rolname='spsrepo'\"" | grep -q 1 || su postgres -c "createuser spsrepo"
su postgres -c "psql -X -At -c \"select 1 from pg_database where datname='sps'\"" | grep -q 1 || su postgres -c "createdb -O spsrepo sps"
install -m 644 "$HERE/schema.sql" /tmp/sps-schema.sql
su spsrepo -c "psql -X -q -v ON_ERROR_STOP=1 -d sps -f /tmp/sps-schema.sql"; rm -f /tmp/sps-schema.sql

# arquitecturas adicionales en el árbol de la mirror (x86_64 = equipos de desarrollo con sps.sps)
for ch in nebula pulsar quasar singularity eventhorizon; do for r in main space mtl; do
  for k in apps tools libs; do mkdir -p "/srv/sps/pkg/$ch/$r/x86_64/$k"; done; chown -R spspub "/srv/sps/pkg/$ch/$r/x86_64" 2>/dev/null || true
done; done

echo "listo. Comprobación:"
su spsrepo -c "psql -X -d sps -c '\\dt'"
echo "Desde tu PC:  ssh spsrepo@192.168.1.17 psql -d sps -c 'select count(*) from packages'"
