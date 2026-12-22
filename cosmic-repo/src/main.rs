//! cosmic-repo — herramienta del servidor de repositorio de CosmicOS (SPS).
//!
//! Fase 1: un solo binario con todos los pasos que antes eran scripts sueltos (`repo-server/`).
//! Los scripts van embebidos (ver `scripts.rs`) y se ejecutan sin cambios, así que el comportamiento es el
//! ya probado. Fases siguientes: portar `build/sign/verify/export` a Rust sobre el crate `sps-engine`, un
//! `mirror init` de un solo comando y, más adelante, metadatos TUF y procedencia SLSA (spec 8.1, 8.2 y 8.4).

mod scripts;

use std::os::unix::process::ExitStatusExt;
use std::process::{Command, ExitCode};

/// (subcomando, script, descripción)
const COMMANDS: &[(&str, &str, &str)] = &[
    ("add", "repo-add.sh", "registrar un .sps ya firmado en el catálogo (PostgreSQL)"),
    ("export", "repo-export.sh", "exportar el índice desde el catálogo y cruzarlo con los archivos"),
    ("sign", "repo-sign.sh", "firmar index.json con la clave del repositorio"),
    ("verify", "repo-verify.sh", "verificar un repositorio como lo hará el cliente"),
    ("release", "repo-release.sh", "exportar + firmar + verificar + publicar, de punta a punta"),
    ("publish", "mirror-publish.sh", "subir una carpeta a la mirror (archivos primero, índice al final)"),
    ("mirror-setup", "mirror-setup.sh", "montar nginx y el árbol de carpetas en la mirror (Alpine, root)"),
    ("server-setup", "repo-server-setup.sh", "preparar PostgreSQL en la mirror (Alpine, root)"),
    ("demo", "repo-demo.sh", "prueba completa con base de datos y claves desechables"),
    ("demo-add", "repo-add-demo.sh", "prueba de add + release con base de datos y claves desechables"),
];

fn usage() -> String {
    let mut s = String::from("cosmic-repo — repositorio central de CosmicOS (SPS)\n\nUso: cosmic-repo <comando> [argumentos]\n\nComandos:\n");
    for (c, _, d) in COMMANDS {
        s.push_str(&format!("  {c:<13} {d}\n"));
    }
    s.push_str("  schema        imprimir el esquema SQL del catálogo\n");
    s.push_str("  format        imprimir la descripción del formato del repositorio\n");
    s.push_str("  scripts <dir> extraer los scripts embebidos en una carpeta nueva\n");
    s.push_str("  version       versión de esta herramienta\n\n");
    s.push_str("Cada comando, sin argumentos, muestra su propio modo de uso.\n");
    s.push_str("Variable COSMIC_REPO_TMP: carpeta donde extraer los scripts (por defecto la temporal del sistema; debe permitir ejecutar).\n");
    s
}

fn script_for(cmd: &str) -> Option<&'static str> {
    COMMANDS.iter().find(|(c, _, _)| *c == cmd).map(|(_, f, _)| *f)
}

fn run(file: &str, rest: &[String]) -> ExitCode {
    let script = scripts::get(file).expect("script embebido");
    let tmp = match scripts::TempDir::new().and_then(|t| scripts::extract(&t.0).map(|_| t)) {
        Ok(t) => t,
        Err(e) => {
            eprintln!("cosmic-repo: no pude preparar la carpeta temporal: {e}");
            return ExitCode::from(1);
        }
    };
    let interp = scripts::interpreter(script.body);
    match Command::new(&interp).arg(tmp.0.join(file)).args(rest).status() {
        Ok(st) => match st.code() {
            Some(c) => ExitCode::from(c.clamp(0, 255) as u8),
            None => ExitCode::from((128 + st.signal().unwrap_or(0)).clamp(0, 255) as u8),
        },
        Err(e) => {
            eprintln!("cosmic-repo: no pude ejecutar '{interp}': {e}");
            ExitCode::from(127)
        }
    }
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.first().map(String::as_str) {
        None | Some("-h" | "--help" | "help") => {
            print!("{}", usage());
            ExitCode::SUCCESS
        }
        Some("-V" | "--version" | "version") => {
            println!("cosmic-repo {}", env!("CARGO_PKG_VERSION"));
            ExitCode::SUCCESS
        }
        Some("schema") => {
            print!("{}", scripts::get("schema.sql").unwrap().body);
            ExitCode::SUCCESS
        }
        Some("format") => {
            print!("{}", scripts::get("repo-format.md").unwrap().body);
            ExitCode::SUCCESS
        }
        Some("scripts") => {
            let Some(dir) = args.get(1) else {
                eprintln!("uso: cosmic-repo scripts <carpeta-nueva>");
                return ExitCode::from(2);
            };
            let r = std::fs::DirBuilder::new().mode_700().create(dir).and_then(|_| scripts::extract(std::path::Path::new(dir)));
            match r {
                Ok(()) => {
                    println!("extraídos {} archivos en {dir}", scripts::FILES.len());
                    ExitCode::SUCCESS
                }
                Err(e) => {
                    eprintln!("cosmic-repo: {dir}: {e} (la carpeta no debe existir)");
                    ExitCode::from(1)
                }
            }
        }
        Some(cmd) => match script_for(cmd) {
            Some(file) => run(file, &args[1..]),
            None => {
                eprintln!("cosmic-repo: comando desconocido '{cmd}'\n");
                eprint!("{}", usage());
                ExitCode::from(2)
            }
        },
    }
}

trait Mode700 {
    fn mode_700(&mut self) -> &mut Self;
}
impl Mode700 for std::fs::DirBuilder {
    fn mode_700(&mut self) -> &mut Self {
        use std::os::unix::fs::DirBuilderExt;
        self.mode(0o700)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cada_comando_apunta_a_un_script_embebido() {
        for (c, f, _) in COMMANDS {
            assert!(scripts::get(f).is_some(), "{c} -> {f} no está embebido");
        }
        let mut names: Vec<_> = COMMANDS.iter().map(|c| c.0).collect();
        names.sort();
        let n = names.len();
        names.dedup();
        assert_eq!(n, names.len());
    }

    #[test]
    fn resuelve_comandos() {
        assert_eq!(script_for("release"), Some("repo-release.sh"));
        assert_eq!(script_for("nada"), None);
    }
}
