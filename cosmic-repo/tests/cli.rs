//! Pruebas del binario. Las que necesitan PostgreSQL, gpg, jq, zstd o rsync se omiten (con aviso) si faltan.
use std::path::PathBuf;
use std::process::{Command, Output};

fn bin() -> Command {
    Command::new(env!("CARGO_BIN_EXE_cosmic-repo"))
}
fn out(o: &Output) -> String {
    format!("{}{}", String::from_utf8_lossy(&o.stdout), String::from_utf8_lossy(&o.stderr))
}
fn which(p: &str) -> bool {
    std::env::var_os("PATH").map(|v| std::env::split_paths(&v).any(|d| d.join(p).is_file())).unwrap_or(false)
}
fn pg_dir() -> Option<PathBuf> {
    let rd = std::fs::read_dir("/usr/lib/postgresql").ok()?;
    let mut v: Vec<_> = rd.flatten().map(|e| e.path().join("bin")).filter(|p| p.join("initdb").is_file()).collect();
    v.sort();
    v.pop()
}
fn have_pg() -> bool {
    pg_dir().is_some() || (which("initdb") && which("pg_ctl"))
}

#[test]
fn ayuda_lista_los_comandos() {
    let o = bin().arg("--help").output().unwrap();
    assert!(o.status.success());
    let t = out(&o);
    for c in ["add", "export", "sign", "verify", "release", "publish", "mirror-setup", "server-setup", "demo", "schema"] {
        assert!(t.contains(&format!("  {c}")), "falta {c} en la ayuda:\n{t}");
    }
}

#[test]
fn comando_desconocido_sale_con_2() {
    let o = bin().arg("nada").output().unwrap();
    assert_eq!(o.status.code(), Some(2));
    assert!(out(&o).contains("comando desconocido"));
}

#[test]
fn schema_y_formato_son_los_de_la_version_2() {
    let o = bin().arg("schema").output().unwrap();
    let t = out(&o);
    assert!(o.status.success() && t.contains("export_index") && t.contains("'format', 2") && t.contains("package_kind"));
    let o = bin().arg("format").output().unwrap();
    assert!(out(&o).contains("Formato del repositorio SPS (v2)"));
}

#[test]
fn sin_argumentos_cada_comando_muestra_su_uso_y_sale_con_2() {
    for c in ["add", "export", "sign", "verify", "release", "publish"] {
        let o = bin().arg(c).output().unwrap();
        assert_eq!(o.status.code(), Some(2), "{c}: {}", out(&o));
        assert!(out(&o).contains("Uso"), "{c} no mostró su uso: {}", out(&o));
    }
}

#[test]
fn scripts_se_extrae_y_la_sintaxis_es_valida() {
    let d = std::env::temp_dir().join(format!("cr-test-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    let o = bin().arg("scripts").arg(&d).output().unwrap();
    assert!(o.status.success(), "{}", out(&o));
    for e in std::fs::read_dir(&d).unwrap().flatten() {
        let p = e.path();
        if p.extension().is_some_and(|x| x == "sh") {
            let sh = if std::fs::read_to_string(&p).unwrap().starts_with("#!/bin/sh") { "sh" } else { "bash" };
            let r = Command::new(sh).arg("-n").arg(&p).output().unwrap();
            assert!(r.status.success(), "{}: {}", p.display(), out(&r));
        }
    }
    // no sobrescribe: la carpeta ya existe
    assert!(!bin().arg("scripts").arg(&d).status().unwrap().success());
    let _ = std::fs::remove_dir_all(&d);
}

fn run_demo(cmd: &str, needs: &[&str], ok_text: &str) {
    if !have_pg() || needs.iter().any(|n| !which(n)) {
        eprintln!("OMITIDA: faltan postgresql/{needs:?}");
        return;
    }
    let mut c = bin();
    c.arg(cmd);
    let o = c.output().unwrap();
    let t = out(&o);
    assert!(o.status.success(), "{cmd} falló:\n{t}");
    assert!(t.contains(ok_text), "{cmd}: no terminó con '{ok_text}':\n{t}");
}

#[test]
fn demo_atraves_del_binario() {
    run_demo("demo", &["gpg", "jq"], "TODAS LAS PRUEBAS PASARON");
}

#[test]
fn demo_add_atraves_del_binario() {
    run_demo("demo-add", &["gpg", "jq", "zstd", "rsync"], "TODAS LAS PRUEBAS PASARON");
}
