# Formato del repositorio SPS (v2)

## Flujo
```
PostgreSQL (privado, fuente de verdad)
   └─ repo-export.sh  → index.json + paquetes (comprueba tamaño y SHA-256 contra la base)
        └─ repo-sign.sh → index.json.sig   (clave del repositorio, en TU máquina, nunca en la mirror)
             └─ mirror-publish.sh → mirror nginx (estática, no confiable)
cliente SPS: descarga → repo-verify (cadena completa) → recién ahí arma su SQLite local
```
El cliente **nunca abre un SQLite descargado**: solo JSON verificado.

## Dos firmas, dos preguntas
| Firma | Quién firma | Responde |
|---|---|---|
| `index.json.sig` | clave del **repositorio** | ¿este catálogo es el oficial y está fresco? |
| `<paquete>.sps.sig` | clave del **desarrollador** | ¿esto lo hizo quien dice haberlo hecho? |

## Tipos de paquete y carpetas de la mirror
Cada paquete es de un tipo (`package_kind`): `app` (aplicación con sandbox de app), `tool` (utilidad de terminal) o
`library` (código que carga otro programa; no declara permisos). El tipo manda en el manifiesto firmado; la carpeta solo
es almacenamiento, y el cliente rechaza el paquete si manifiesto, índice y carpeta no coinciden.
```
pkg/<canal>/<repo>/<arch>/
├── index.json  index.json.sig      (UNO por arquitectura, con todos los tipos)
├── apps/   <nombre>-<versión>-<arch>.sps(.sig)
├── tools/  ...
└── libs/   ...
```
Un nombre solo puede tener un tipo, y un paquete no cambia de tipo entre versiones. Ids reservados: `tools`, `libs`, `bin`, `lib`, `share`.

El `Manifest.json` va dentro del .sps; el índice trae su `manifest_sha256` para comparar tras desempaquetar.

## index.db.zst (índice en SQLite)

Mismo contenido que `index.json`, en una base SQLite comprimida con zstd, junto a su firma `index.db.zst.sig`
(OpenPGP desasociada, **sobre el archivo comprimido**, con la clave del repositorio). Lo genera `sps-engine make-db`
dentro de `repo-release.sh` si hay motor (`SPS_ENGINE_BIN`); si no, se publica solo el JSON.

- Tablas: `meta` (schema, format, channel, repo, arch, generated_at, expires_at, index_sha256), `packages`,
  `dependencies` (con su posición), `revoked_keys`. `application_id` = 0x53505344 ("SPSD"), `user_version` = esquema (1).
- El cliente **verifica la firma antes de descomprimir o abrir nada**, descomprime con tope de 64 MiB, abre en solo
  lectura con las defensas de SQLite y pasa el resultado por las MISMAS validaciones que el JSON (formato, vigencia,
  nombres, dependencias). El anti-rollback compara `generated_at` entre ambas formas.
- `sps -Sy` pide primero el `.db`; si la mirror contesta 404 o el motor lo rechaza (p. ej. esquema nuevo), usa `index.json`.
- `sps-engine verify-repo` exige que, si existe, el `.db` describa exactamente lo mismo que el JSON.
- Solo hay una forma guardada en el cliente a la vez (`/var/lib/sps/sync/<repo>/`).

## index.json
`format`, `channel`, `repo`, `arch`, `generated_at`, `expires_at` (UTC), `revoked_keys[]`,
`packages[]` = `{name, package_kind, version, file, size, sha256, manifest_sha256, tag, developer}` (`developer` = huella OpenPGP). `format` es 2: el formato 1 (sin `package_kind`) se rechaza.

## Verificación en el cliente (orden obligatorio, cualquier fallo = rechazar)
1. `index.json.sig` válida y hecha por la huella del repositorio (llavero separado del de desarrolladores).
2. `now < expires_at` (anti-rollback/congelado: un índice viejo se rechaza aunque la firma sea buena).
3. Por paquete: tamaño y SHA-256 iguales a los del índice.
4. `.sps.sig` válida y firmada por **la huella que dice el índice**.
5. Esa huella **no** está en `revoked_keys` (estado `cryo`/`revoked` en la base).
6. Tras desempaquetar: SHA-256 del `Manifest.json` = `manifest_sha256`.

## Avisos
- El reloj: en el guest es 1970 hasta que se ponga la hora; sin hora correcta el paso 2 rechaza todo (a propósito). Hay que fijar el reloj al arrancar (o usar el `Date` de la respuesta HTTPS como respaldo).
- `expires_at` por defecto 168 h: hay que re-exportar y re-firmar al menos semanalmente (cron en tu PC).
- Poscuántico: GnuPG no trae ML-DSA estable. Cuando exista, se añade una segunda firma (`index.json.mldsa.sig`) y el cliente exige **ambas**; el esquema no cambia.
