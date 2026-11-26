#!/bin/bash
# Cosmic Build System - Dependency Manager
# Asegura que solo se instalen módulos de Qt Quick y Declarative

# RESTRICCIÓN CRÍTICA: No permitir QtWebEngine
export QT_NO_ENGINE="1"
export QT_WEBENGINE_DISABLED="1"

install_qt_dependencies() {
    echo "[cosmic-build] Configurando dependencias de Qt Quick..."
    # Simulación de comando de descarga/configuración
    # En un entorno real, esto llamaría a un script de descarga o al gestor de paquetes del sistema
    echo "Installing: QtQuick, QtDeclarative, QtMultimedia, QtQml"
    echo "Skipping: QtWebEngine (RESTRICCIÓN DE SEGURIDAD)"
}

if [[ "$1" == "--setup-qt" ]]; then
    install_qt_dependencies
fi
