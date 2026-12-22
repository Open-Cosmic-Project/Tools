//! Los scripts del servidor de repositorio, embebidos en el binario.
//!
//! La fuente es `tools/cosmic-repo/scripts/` (una sola carpeta plana). Al ejecutar un subcomando se
//! extraen a una carpeta temporal privada (modo 0700, creada de forma atómica) y se ejecutan desde ahí:
//! así los scripts se encuentran entre sí (`repo-release.sh` llama a `repo-export.sh`, etc.) y el binario
//! no depende de que exista ninguna carpeta en el equipo. No hay secretos en esos archivos.

use std::fs::{self, DirBuilder, OpenOptions};
use std::io::{self, Write};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};

pub struct Script {
    pub name: &'static str,
    pub body: &'static str,
}

macro_rules! embed {
    ($($f:literal),* $(,)?) => {
        &[$(Script { name: $f, body: include_str!(concat!("../scripts/", $f)) }),*]
    };
}

pub const FILES: &[Script] = embed![
    "repo-add.sh",
    "repo-add-demo.sh",
    "repo-demo.sh",
    "repo-export.sh",
    "repo-release.sh",
    "repo-server-setup.sh",
    "repo-sign.sh",
    "repo-verify.sh",
    "mirror-publish.sh",
    "mirror-setup.sh",
    "schema.sql",
    "sps.conf",
    "repo-format.md",
];

pub fn get(name: &str) -> Option<&'static Script> {
    FILES.iter().find(|s| s.name == name)
}

/// Intérprete que pide la primera línea (`#!/usr/bin/env bash` -> `bash`, `#!/bin/sh` -> `sh`).
pub fn interpreter(body: &str) -> String {
    let first = body.lines().next().unwrap_or("");
    let Some(rest) = first.strip_prefix("#!") else { return "sh".into() };
    let mut parts = rest.split_whitespace();
    let prog = parts.next().unwrap_or("sh");
    let base = Path::new(prog).file_name().and_then(|s| s.to_str()).unwrap_or("sh");
    if base == "env" {
        parts.next().unwrap_or("sh").to_string()
    } else {
        base.to_string()
    }
}

/// Escribe todos los archivos en `dir` (que debe existir). Los `.sh` quedan ejecutables solo para el dueño.
pub fn extract(dir: &Path) -> io::Result<()> {
    for s in FILES {
        let mode = if s.name.ends_with(".sh") { 0o700 } else { 0o600 };
        let mut f = OpenOptions::new().write(true).create_new(true).mode(mode).open(dir.join(s.name))?;
        f.write_all(s.body.as_bytes())?;
    }
    Ok(())
}

/// Carpeta temporal privada que se borra al soltarla.
pub struct TempDir(pub PathBuf);

impl TempDir {
    pub fn new() -> io::Result<TempDir> {
        let base = std::env::var_os("COSMIC_REPO_TMP").map(PathBuf::from).unwrap_or_else(std::env::temp_dir);
        let nanos = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0);
        let path = base.join(format!("cosmic-repo-{}-{}", std::process::id(), nanos));
        // no recursivo y sin reutilizar: si ya existe (o es un enlace puesto por otro) falla en vez de seguirlo
        DirBuilder::new().mode(0o700).create(&path)?;
        Ok(TempDir(path))
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nombres_unicos_y_con_contenido() {
        let mut v: Vec<_> = FILES.iter().map(|s| s.name).collect();
        v.sort();
        let n = v.len();
        v.dedup();
        assert_eq!(n, v.len(), "nombres repetidos");
        for s in FILES {
            assert!(!s.body.trim().is_empty(), "{} está vacío", s.name);
        }
    }

    #[test]
    fn los_sh_traen_shebang_conocido() {
        for s in FILES.iter().filter(|s| s.name.ends_with(".sh")) {
            assert!(s.body.starts_with("#!"), "{} sin shebang", s.name);
            assert!(matches!(interpreter(s.body).as_str(), "bash" | "sh"), "{}: {}", s.name, interpreter(s.body));
        }
    }

    #[test]
    fn interprete() {
        assert_eq!(interpreter("#!/usr/bin/env bash\nx"), "bash");
        assert_eq!(interpreter("#!/bin/sh\nx"), "sh");
        assert_eq!(interpreter("sin shebang"), "sh");
    }

    #[test]
    fn extrae_y_borra() {
        let p;
        {
            let t = TempDir::new().unwrap();
            p = t.0.clone();
            extract(&t.0).unwrap();
            assert!(p.join("schema.sql").is_file());
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(fs::metadata(p.join("repo-add.sh")).unwrap().permissions().mode() & 0o777, 0o700);
            assert_eq!(fs::metadata(&p).unwrap().permissions().mode() & 0o777, 0o700);
        }
        assert!(!p.exists(), "no se borró la carpeta temporal");
    }
}
