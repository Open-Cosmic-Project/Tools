//! Módulo de orquestación de flasheo atómico.
use cosmic_usb::UsbTransport;
use std::fs::File;
use std::io::Read;

use crate::commands::safety;
use crate::commands::session::BootloaderSession;

pub fn run(partition: &str, image_path: &str) -> Result<(), Box<dyn std::error::Error>> {
    //
    // 1. Verificación de seguridad de la partición
    //
    if !safety::is_partition_safe(partition) {
        eprintln!("\x1b[31mError:\x1b[0m La partición '{}' está protegida y no puede ser flasheada.", partition);
        return Err("Partition is protected".into());
    }

    println!("Iniciando procedimiento de flasheo atómico para {}...", partition);

    //
    // 2. Inicialización del transporte
    //
    let transport = UsbTransport::new();
    let devices = transport.scan_devices()?;
    
    let device = devices.first().ok_or("No se detectó ningún dispositivo en modo fastboot")?;
    let session = BootloaderSession::new(transport, device.serial.clone());

    //
    // 3. Pre-flight checks
    //
    if !session.check_unlock_status()? {
        eprintln!("\x1b[31mError:\x1b[0m El dispositivo no está desbloqueado.");
        return Err("Device not unlocked".into());
    }

    //
    // 4. Inyección de Claves y Handshake (Paso Crítico)
    //
    // No se flashea nada hasta que este paso tenga éxito.
    session.inject_cosmic_keys()?;

    //
    // 5. Flasheo de la imagen
    //
    let mut file = File::open(image_path).map_err(|e| format!("Error al abrir la imagen: {}", e))?;
    let mut buffer = [0u8; 1024 * 1024]; // Buffer de 1MB

    loop {
        let bytes_read = file.read(&mut buffer).map_err(|e| format!("Error leyendo archivo: {}", e))?;
        if bytes_read == 0 {
            break; // Fin del archivo
        }

        session.flash_block(&buffer[..bytes_read])?;
        println!("Progreso: Enviado bloque de {} bytes...", bytes_read);
    }

    println!("\x1b[32mÉxito:\x1b[0m Flasheo completado correctamente.");
    Ok(())
}
