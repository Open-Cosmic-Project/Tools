# cosmic-repo

Herramienta del servidor de repositorio de CosmicOS (SPS). Fase 1: un binario que ejecuta, sin cambios, los scripts
de `scripts/` (embebidos con `include_str!`; `scripts/` es la copia oficial, ya no `repo-server/`).

    cosmic-repo --help
    cosmic-repo release <canal> <repo> <arch> <pool> <huella-repo> <claves-dev> <destino>
    cosmic-repo demo          # prueba completa con claves y PostgreSQL desechables

Cambiar un script = editar `scripts/<archivo>` y recompilar. Pruebas: `cargo test -p cosmic-repo`
(las que necesitan postgresql, gpg, jq, zstd o rsync se omiten si faltan).

Siguientes fases: portar build/sign/verify/export a Rust sobre `sps-engine`; `mirror init`; TUF; SLSA.
