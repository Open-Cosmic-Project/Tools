//! Comando `oem` — Comandos OEM específicos.
pub fn run(cmd: &str, args: Vec<&str>) -> Result<(), Box<dyn std::error::Error>> {
    println!("Ejecutando oem {} con args {:?}", cmd, args);
    Ok(())
}