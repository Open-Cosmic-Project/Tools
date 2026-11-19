package main

import (
	"crypto/sha256"
	"encoding/hex"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"
)

// Colores ANSI para presentación estética
const (
	ColorReset   = "\033[0m"
	ColorBold    = "\033[1m"
	ColorCyan    = "\033[36m"
	ColorGreen   = "\033[32m"
	ColorYellow  = "\033[33m"
	ColorRed     = "\033[31m"
	ColorMagenta = "\033[35m"
	ColorGray    = "\033[90m"
)

type Config struct {
	Product  string
	Channel  string
	Target   string
	Action   string
	Jobs     int
	Verbose  bool
	RootDir  string
	OutDir   string
	ToolsDir string
}

func printBanner() {
	fmt.Println(ColorCyan + ColorBold + `
   ____               _        ____  ____ 
  / ___|___  ___ _ __(_) ___  / __ \/ ___|
 | |   / _ \/ __| '_ \ |/ __|/ / _  \___ \
 | |__| (_) \__ \ | | | | (__| | (_) |___) |
  \____\___/|___/_| |_|_|\___|\ \___/|____/ 
                               \____/      ` + ColorReset)
	fmt.Println(ColorGray + "  Sistema Unificado de Compilación — OpenCosmicProject (OCP)" + ColorReset)
	fmt.Println()
}

func main() {
	var cfg Config

	flag.StringVar(&cfg.Product, "product", "phone", "Producto a compilar: phone, desktop")
	flag.StringVar(&cfg.Channel, "channel", "eventhorizon", "Canal de estabilidad: eventhorizon, nebula, pulsar, singularity, quasar")
	flag.StringVar(&cfg.Target, "target", "arm64", "Arquitectura objetivo: arm64, riscv64, x86_64")
	flag.IntVar(&cfg.Jobs, "j", runtime.NumCPU(), "Número de trabajos paralelos")
	flag.BoolVar(&cfg.Verbose, "v", false, "Salida verbosa de compilación")

	flag.Usage = func() {
		printBanner()
		fmt.Printf("%sUso:%s ./cosmic-build [opciones] [meta]\n\n", ColorBold, ColorReset)
		fmt.Printf("%sMetas (targets):%s\n", ColorBold, ColorReset)
		fmt.Printf("  %smilestone1%s      Compila crates del Hito 1 (Rust + Go) [Por defecto]\n", ColorGreen, ColorReset)
		fmt.Printf("  %skernel%s          Compila el kernel Linux LTS con defconfig endurecido\n", ColorGreen, ColorReset)
		fmt.Printf("  %simage%s           Empaqueta la imagen única del sistema en out/$PRODUCT-$TARGET/bin/\n", ColorGreen, ColorReset)
		fmt.Printf("  %sall%s             Compila todo el sistema y empaqueta la imagen única\n", ColorGreen, ColorReset)
		fmt.Printf("  %scheck%s           Verifica integridad y sumas SHA-256 de los artefactos en bin/\n", ColorGreen, ColorReset)
		fmt.Printf("  %sclean%s           Limpia directorios out/ y target/\n\n", ColorGreen, ColorReset)
		fmt.Printf("%sOpciones:%s\n", ColorBold, ColorReset)
		flag.PrintDefaults()
		fmt.Println()
	}

	flag.Parse()

	// Meta por defecto o argumento posicional
	cfg.Action = "milestone1"
	if flag.NArg() > 0 {
		cfg.Action = flag.Arg(0)
	}

	// Localizar la raíz del workspace
	exePath, err := os.Executable()
	if err != nil {
		fmt.Fprintf(os.Stderr, "%sError localizando ejecutable:%s %v\n", ColorRed, ColorReset, err)
		os.Exit(1)
	}
	exeDir := filepath.Dir(exePath)

	// Buscar la raíz recorriendo hacia arriba hasta encontrar cosmic-manifest o Cargo.toml
	rootDir := exeDir
	for {
		if _, err := os.Stat(filepath.Join(rootDir, "cosmic-manifest")); err == nil {
			break
		}
		parent := filepath.Dir(rootDir)
		if parent == rootDir {
			rootDir, _ = os.Getwd()
			break
		}
		rootDir = parent
	}

	cfg.RootDir = rootDir
	cfg.ToolsDir = filepath.Join(rootDir, "tools", "cosmic-build")
	// out/$PRODUCT-$TARGET (ej: out/phone-arm64)
	cfg.OutDir = filepath.Join(rootDir, "out", fmt.Sprintf("%s-%s", cfg.Product, cfg.Target))

	if cfg.Action == "clean" {
		doClean(&cfg)
		return
	}

	printBanner()
	printStatus(&cfg)

	// Ejecutar acción
	startTime := time.Now()
	switch cfg.Action {
	case "milestone1", "all", "kernel", "image", "uki", "stage1", "stage2", "ui", "cmdline", "csh":
		err = runNinjaBuild(&cfg)
	case "check":
		err = runCheckArtifacts(&cfg)
	default:
		fmt.Fprintf(os.Stderr, "%sMeta desconocida:%s %s\n", ColorRed, ColorReset, cfg.Action)
		flag.Usage()
		os.Exit(1)
	}

	elapsed := time.Since(startTime)
	if err != nil {
		fmt.Printf("\n%s✗ Falló la ejecución de '%s'%s (tiempo: %v)\n", ColorRed+ColorBold, cfg.Action, ColorReset, elapsed.Round(time.Millisecond))
		os.Exit(1)
	}

	fmt.Printf("\n%s✓ Meta '%s' completada con éxito%s en %v\n\n", ColorGreen+ColorBold, cfg.Action, ColorReset, elapsed.Round(time.Millisecond))
}

func printStatus(cfg *Config) {
	fmt.Printf(" %s⚙ Configuración de Compilación:%s\n", ColorBold, ColorReset)
	fmt.Printf("   • Producto:     %s%s%s\n", ColorCyan, cfg.Product, ColorReset)
	fmt.Printf("   • Canal:        %s%s%s\n", ColorMagenta, cfg.Channel, ColorReset)
	fmt.Printf("   • Arquitectura: %s%s%s\n", ColorYellow, cfg.Target, ColorReset)
	fmt.Printf("   • Meta:         %s%s%s\n", ColorGreen, cfg.Action, ColorReset)
	fmt.Printf("   • Hilos (jobs): %d\n", cfg.Jobs)
	fmt.Printf("   • Directorios:  %s/bin%s, %s/temp%s, %s/logs%s\n",
		cfg.OutDir, ColorReset, cfg.OutDir, ColorReset, cfg.OutDir, ColorReset)

	// Detección de herramientas de aceleración
	var accels []string
	if _, err := exec.LookPath("ccache"); err == nil {
		accels = append(accels, "ccache (C/C++)")
	}
	if _, err := exec.LookPath("sccache"); err == nil {
		accels = append(accels, "sccache (Rust)")
	}
	if _, err := exec.LookPath("lld"); err == nil {
		accels = append(accels, "lld (Linker)")
	}
	if len(accels) > 0 {
		fmt.Printf("   • Aceleración:  %s%s%s\n", ColorGreen, strings.Join(accels, ", "), ColorReset)
	}
	fmt.Println()
}

func doClean(cfg *Config) {
	fmt.Printf("==> Limpiando directorio de artefactos: %s y target/...\n", cfg.OutDir)
	_ = os.RemoveAll(cfg.OutDir)
	_ = os.RemoveAll(filepath.Join(cfg.RootDir, "target"))
	_ = os.Remove(filepath.Join(cfg.RootDir, ".ninja_log"))
	fmt.Println(ColorGreen + "✓ Limpieza completada con éxito." + ColorReset)
}

func runNinjaBuild(cfg *Config) error {
	binDir := filepath.Join(cfg.OutDir, "bin")
	tempDir := filepath.Join(cfg.OutDir, "temp")
	logsDir := filepath.Join(cfg.OutDir, "logs")

	for _, d := range []string{binDir, tempDir, logsDir} {
		if err := os.MkdirAll(d, 0755); err != nil {
			return fmt.Errorf("error creando directorio %s: %w", d, err)
		}
	}

	logFilePath := filepath.Join(logsDir, "build.log")
	logFile, err := os.OpenFile(logFilePath, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0644)
	if err != nil {
		return fmt.Errorf("error abriendo archivo de logs %s: %w", logFilePath, err)
	}
	defer logFile.Close()

	teeOut := io.MultiWriter(os.Stdout, logFile)
	teeErr := io.MultiWriter(os.Stderr, logFile)

	fmt.Fprintf(logFile, "\n=== [%s] Inicio de compilación: Producto=%s Target=%s Canal=%s Meta=%s ===\n",
		time.Now().Format("2006-01-02 15:04:05"), cfg.Product, cfg.Target, cfg.Channel, cfg.Action)

	// 1. Asegurar generación de build.ninja
	genScript := filepath.Join(cfg.ToolsDir, "ninja", "generate_ninja.sh")
	genCmd := exec.Command(genScript, cfg.Product, cfg.Channel, cfg.Target, cfg.RootDir, cfg.OutDir)
	genCmd.Stdout = teeOut
	genCmd.Stderr = teeErr
	if err := genCmd.Run(); err != nil {
		return fmt.Errorf("error generando build.ninja: %w", err)
	}

	// 2. Invocar Ninja con streaming en tiempo real
	ninjaFile := filepath.Join(cfg.OutDir, "build.ninja")
	args := []string{"-f", ninjaFile, "-j", fmt.Sprintf("%d", cfg.Jobs)}
	if cfg.Verbose {
		args = append(args, "-v")
	}
	args = append(args, cfg.Action)

	fmt.Printf("%s==> Ejecutando motor Ninja para la meta '%s' (logs en vivo en %s)...%s\n",
		ColorCyan, cfg.Action, filepath.Join("out", fmt.Sprintf("%s-%s", cfg.Product, cfg.Target), "logs", "build.log"), ColorReset)

	ninjaCmd := exec.Command("ninja", args...)
	ninjaCmd.Stdout = teeOut
	ninjaCmd.Stderr = teeErr
	ninjaCmd.Env = append(os.Environ(),
		fmt.Sprintf("CARGO_TARGET_DIR=%s", filepath.Join(cfg.RootDir, "target")),
		"CLICOLOR_FORCE=1",
		"NINJA_STATUS=[%f/%t - %es] ",
	)

	return ninjaCmd.Run()
}

func runCheckArtifacts(cfg *Config) error {
	binDir := filepath.Join(cfg.OutDir, "bin")
	fmt.Printf("==> Verificando artefactos compilados en %s...\n", binDir)

	if _, err := os.Stat(binDir); os.IsNotExist(err) {
		return fmt.Errorf("directorio bin/ no existe en %s. Ejecuta './cosmic-build milestone1' primero", cfg.OutDir)
	}

	var count int
	err := filepath.Walk(binDir, func(path string, info os.FileInfo, err error) error {
		if err != nil || info.IsDir() {
			return nil
		}

		hashStr, err := calculateSHA256(path)
		if err != nil {
			return err
		}

		relPath, _ := filepath.Rel(cfg.RootDir, path)
		fmt.Printf("  %s✓%s %-38s %s[%7d B]%s %s%s%s\n",
			ColorGreen, ColorReset,
			relPath,
			ColorGray, info.Size(), ColorReset,
			ColorCyan, hashStr[:16]+"...", ColorReset,
		)
		count++
		return nil
	})

	if err != nil {
		return err
	}

	fmt.Printf("\n==> Total de artefactos verificados: %s%d%s\n", ColorBold, count, ColorReset)
	return nil
}

func calculateSHA256(filePath string) (string, error) {
	file, err := os.Open(filePath)
	if err != nil {
		return "", err
	}
	defer file.Close()

	hasher := sha256.New()
	if _, err := io.Copy(hasher, file); err != nil {
		return "", err
	}

	return hex.EncodeToString(hasher.Sum(nil)), nil
}
