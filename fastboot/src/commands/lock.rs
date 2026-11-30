//! Comando `lock` — Bloquea el bootloader.
pub fn run() -> Result<(), Box<dyn std::error::Error>> {
    println!("Bloqueando el bootloader...");
    Ok(())
}