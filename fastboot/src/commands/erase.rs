//! Comando `erase` — Borra una partición.
pub fn run(partition: &str) -> Result<(), Box<dyn std::error::Error>> {
    println!("Borrando partición {}...", partition);
    Ok(())
}