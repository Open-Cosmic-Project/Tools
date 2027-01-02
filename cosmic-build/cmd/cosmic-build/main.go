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
	"regexp"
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
	Platform string // qemu | device | vbox  (gen/platforms/*.sh)
	Device   string // carpeta en device/ (obligatoria con -platform device)
	NoPrep   bool   // no preparar el sysroot automáticamente
	GPU      string // auto | on | off: incluir Vulkan-Loader + Mesa en all/imagen
	AllowPy  bool   // permite Python 3 + mako SOLO como herramienta de compilación de Mesa (prepare-gpu)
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

// Entradas que acaban en nombres de archivo y en comandos de shell de build.ninja: se validan antes.
// Un nombre con ".." o "/" resolvería a otro archivo (equivalencia de rutas) y una ruta con espacios,
// comillas o "$" rompería o inyectaría código en los comandos.
var (
	nameRe = regexp.MustCompile(`^[a-z0-9][a-z0-9._-]*$`)
	pathRe = regexp.MustCompile(`^[A-Za-z0-9_./+@,=-]+$`)
)

func checkName(what, v string, optional bool) error {
	if v == "" && optional {
		return nil
	}
	if !nameRe.MatchString(v) || strings.Contains(v, "..") {
		return fmt.Errorf("%s no válido: %q (solo a-z 0-9 . _ - ; sin '..')", what, v)
	}
	return nil
}

func checkPath(what, v string) error {
	if !pathRe.MatchString(v) {
		return fmt.Errorf("%s contiene caracteres que el shell o Ninja interpretarían: %q (usa solo letras, números y _ . / + @ , = - ; mueve el árbol o usa un enlace simbólico)", what, v)
	}
	return nil
}

func validateConfig(cfg *Config) error {
	for _, c := range []struct {
		what, v string
		opt     bool
	}{{"producto", cfg.Product, false}, {"canal", cfg.Channel, false}, {"arquitectura", cfg.Target, false}, {"plataforma", cfg.Platform, true}, {"dispositivo", cfg.Device, true}} {
		if err := checkName(c.what, c.v, c.opt); err != nil {
			return err
		}
	}
	if err := checkPath("la raíz del proyecto", cfg.RootDir); err != nil {
		return err
	}
	return checkPath("el directorio de salida", cfg.OutDir)
}

func main() {
	var cfg Config

	flag.StringVar(&cfg.Product, "product", "phone", "Producto a compilar: phone, tablet, desktop")
	flag.StringVar(&cfg.Channel, "channel", "eventhorizon", "Canal de estabilidad: eventhorizon, nebula, pulsar, singularity, quasar")
	flag.StringVar(&cfg.Target, "target", "arm64", "Arquitectura objetivo: arm64, riscv64, x86_64")
	flag.IntVar(&cfg.Jobs, "j", runtime.NumCPU(), "Número de trabajos paralelos")
	flag.BoolVar(&cfg.Verbose, "v", false, "Salida verbosa de compilación")
	flag.StringVar(&cfg.Platform, "platform", envOr("COSMIC_PLATFORM", "qemu"), "Plataforma: qemu, device, vbox (ver tools/cosmic-build/ninja/gen/platforms)")
	flag.StringVar(&cfg.Device, "device", os.Getenv("COSMIC_DEVICE"), "Carpeta en device/ cuyo fragmento de kernel se fusiona (obligatoria con -platform device)")
	flag.BoolVar(&cfg.NoPrep, "no-prepare", os.Getenv("COSMIC_PREPARE") == "off", "No preparar automáticamente las librerías del sysroot")
	flag.StringVar(&cfg.GPU, "gpu", envOr("COSMIC_GPU", "auto"), "Pila gráfica (Vulkan-Loader + Mesa) en all/imagen: auto (si ya está o das -allow-python-buildtools), on, off")
	flag.BoolVar(&cfg.AllowPy, "allow-python-buildtools", os.Getenv("COSMIC_ALLOW_PYTHON_BUILDTOOLS") == "1", "Acepta Python 3 + mako del host solo para compilar Mesa (meta prepare-gpu)")

	flag.Usage = func() {
		printBanner()
		fmt.Printf("%sUso:%s ./cosmic-build [opciones] [meta]\n\n", ColorBold, ColorReset)
		fmt.Printf("%sMetas (targets):%s\n", ColorBold, ColorReset)
		fmt.Printf("  %smilestone1%s      Compila crates del Hito 1 (Rust + Go) [Por defecto]\n", ColorGreen, ColorReset)
		fmt.Printf("  %skernel%s          Compila el kernel Linux LTS con defconfig endurecido\n", ColorGreen, ColorReset)
		fmt.Printf("  %simage%s           Empaqueta la imagen única del sistema en out/$PRODUCT-$TARGET/bin/\n", ColorGreen, ColorReset)
		fmt.Printf("  %ssdk%s             Compila bibliotecas cargables CosmicUI (.so) y valida cabeceras C11/C++20\n", ColorGreen, ColorReset)
		fmt.Printf("  %sall%s             Compila todo el sistema y empaqueta la imagen única\n", ColorGreen, ColorReset)
		fmt.Printf("  %scheck%s           Verifica integridad y sumas SHA-256 de los artefactos en bin/\n", ColorGreen, ColorReset)
		fmt.Printf("  %sprepare%s         Compila las librerías C del sysroot (toolchain/sysroot.sh); 'all' ya lo hace solo si falta\n", ColorGreen, ColorReset)
		fmt.Printf("  %sprepare-gpu%s     Vulkan-Loader + Mesa (Venus/virgl) + GBM/EGL; 'all' lo incluye (ver -gpu); compilarlo requiere -allow-python-buildtools\n", ColorGreen, ColorReset)
		fmt.Printf("  %svbox%s            Disco .vdi para VirtualBox (solo -platform vbox -target x86_64)\n", ColorGreen, ColorReset)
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
	// out/$PRODUCT-$TARGET (ej: out/phone-arm64); con otra plataforma que qemu: out/$PRODUCT-$TARGET-$PLATFORM
	outName := fmt.Sprintf("%s-%s", cfg.Product, cfg.Target)
	if cfg.Platform != "" && cfg.Platform != "qemu" {
		outName += "-" + cfg.Platform
	}
	cfg.OutDir = filepath.Join(rootDir, "out", outName)

	if err := validateConfig(&cfg); err != nil {
		fmt.Fprintf(os.Stderr, "%sError:%s %v\n", ColorRed, ColorReset, err)
		os.Exit(2)
	}

	if cfg.Action == "clean" {
		doClean(&cfg)
		return
	}

	printBanner()
	printStatus(&cfg)

	// Ejecutar acción
	startTime := time.Now()
	switch cfg.Action {
	case "milestone1", "all", "kernel", "image", "uki", "stage1", "stage2", "ui", "sdk", "cmdline", "csh",
		"prepare", "prepare-gpu", "vbox":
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

func envOr(name, def string) string {
	if v := os.Getenv(name); v != "" {
		return v
	}
	return def
}

func printStatus(cfg *Config) {
	fmt.Printf(" %s⚙ Configuración de Compilación:%s\n", ColorBold, ColorReset)
	fmt.Printf("   • Producto:     %s%s%s\n", ColorCyan, cfg.Product, ColorReset)
	fmt.Printf("   • Canal:        %s%s%s\n", ColorMagenta, cfg.Channel, ColorReset)
	fmt.Printf("   • Arquitectura: %s%s%s\n", ColorYellow, cfg.Target, ColorReset)
	fmt.Printf("   • Plataforma:   %s%s%s\n", ColorCyan, cfg.Platform, ColorReset)
	if cfg.Device != "" {
		fmt.Printf("   • Dispositivo:  %s%s%s\n", ColorCyan, cfg.Device, ColorReset)
	}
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
	genCmd.Env = append(os.Environ(), "COSMIC_PLATFORM="+cfg.Platform)
	if cfg.Device != "" {
		genCmd.Env = append(genCmd.Env, "COSMIC_DEVICE="+cfg.Device)
	}
	if cfg.NoPrep {
		genCmd.Env = append(genCmd.Env, "COSMIC_PREPARE=off")
	}
	genCmd.Env = append(genCmd.Env, "COSMIC_GPU="+cfg.GPU)
	if cfg.AllowPy {
		genCmd.Env = append(genCmd.Env, "COSMIC_ALLOW_PYTHON_BUILDTOOLS=1")
	}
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
		ColorCyan, cfg.Action, filepath.Join(strings.TrimPrefix(cfg.OutDir, cfg.RootDir+string(filepath.Separator)), "logs", "build.log"), ColorReset)

	ninjaCmd := exec.Command("ninja", args...)
	ninjaCmd.Stdout = teeOut
	ninjaCmd.Stderr = teeErr
	ninjaCmd.Env = append(os.Environ(),
		fmt.Sprintf("CARGO_TARGET_DIR=%s", filepath.Join(cfg.RootDir, "target")),
		"CLICOLOR_FORCE=1",
		"NINJA_STATUS=[%f/%t - %es] ",
	)
	if cfg.AllowPy {
		// Solo lo lee toolchain/sysroot-gpu.sh; no forma parte de la línea de comando de ninja (ver gen/sections/prepare.sh).
		ninjaCmd.Env = append(ninjaCmd.Env, "ALLOW_PYTHON_BUILDTOOLS=1")
	}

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
