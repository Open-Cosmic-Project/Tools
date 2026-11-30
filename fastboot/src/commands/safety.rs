//! Módulo de seguridad para validación de particiones y estados.

/// Particiones prohibidas que nunca deben ser flasheadas por cosmic-fastboot.
/// Estas contienen datos críticos de identidad y configuración de fábrica.
pub const PROHIBITED_PARTITIONS: &[&str] = &[
    "imei",
    "oeminfo",
    "efs",
    "nvdata",
    "nvdata_small",
    "persist",
    "modem_st",
    "modem_config",
    "metadata", // Depende del contexto, pero en muchos dispositivos es sensible
];

/// Verifica si la partición solicitada es segura para flashear.
pub fn is_partition_safe(partition: &str) -> bool {
    let lower_partition = partition.to_lowercase();
    !PROHIBITED_PARTITIONS.iter().any(|&p| lower_partition.contains(p))
}
