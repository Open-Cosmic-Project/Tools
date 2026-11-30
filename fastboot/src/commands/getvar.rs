//! Comando `getvar` — Obtiene variables del bootloader.
pub fn run(var: &str) -> Result<(), Box<dyn std::error::Error>> {
    println!("Obteniendo variable: {}", var);
    Ok(())
}