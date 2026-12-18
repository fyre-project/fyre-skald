package main

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import showcase "fyre:showcase"

when ODIN_OS == .Darwin {
	foreign import libc "system:c"
	@(default_calling_convention = "c")
	foreign libc {
		setenv :: proc(name: cstring, value: cstring, overwrite: c.int) -> c.int ---
	}
}

configure_platform_vulkan_env :: proc() {
	when ODIN_OS == .Darwin {
		// Ensure Homebrew Vulkan loader + MoltenVK ICD are discovered automatically on macOS
		// without overwriting explicit user environment variables (`overwrite = 0`).
		_ = setenv("DYLD_FALLBACK_LIBRARY_PATH", "/opt/homebrew/lib:/usr/local/lib", 0)
		_ = setenv("VK_ICD_FILENAMES", "/opt/homebrew/etc/vulkan/icd.d/MoltenVK_icd.json", 0)
	}
}

print_usage :: proc() {
	fmt.println("Fyre Skald Showcase (Odin + Vulkan 1.3 + SDL3 · client-spec v1.2.0)")
	fmt.println("")
	fmt.println("Usage:")
	fmt.println("  fyre-skald-showcase [options]")
	fmt.println("")
	fmt.println("Options:")
	fmt.println("  --route <path>       Initial showcase route (e.g. /vss, /forms, /desktop-native)")
	fmt.println("  --theme <light|dark> Initial color scheme (default: dark)")
	fmt.println("  --inspector          Open the 3-tab monospace Source Inspector on launch")
	fmt.println("  --snap <path.png>    Render a 2x HiDPI offscreen Vulkan PNG snapshot and exit")
	fmt.println("  --check              Sweep all 16 routes headlessly and verify zero errors")
	fmt.println("  --bench              Run VML+VSS + 4,000-op incremental RenderOp benchmark")
	fmt.println("  -h, --help           Show this help text")
}

main :: proc() {
	configure_platform_vulkan_env()

	cfg := showcase.Shell_Config{
		initial_route  = "/counter",
		dark_theme     = true,
		open_inspector = false,
	}
	do_check := false
	do_bench := false
	snap_path := ""

	args := os.args[1:]
	for i := 0; i < len(args); i += 1 {
		a := args[i]
		switch {
		case a == "run":
			continue
		case a == "-h" || a == "--help":
			print_usage()
			return
		case a == "--check":
			do_check = true
		case a == "--bench":
			do_bench = true
		case a == "--inspector":
			cfg.open_inspector = true
		case a == "--route" && i + 1 < len(args):
			i += 1
			cfg.initial_route = args[i]
		case strings.has_prefix(a, "--route="):
			cfg.initial_route = a[len("--route="):]
		case a == "--theme" && i + 1 < len(args):
			i += 1
			cfg.dark_theme = strings.to_lower(args[i], context.temp_allocator) != "light"
		case strings.has_prefix(a, "--theme="):
			val := a[len("--theme="):]
			cfg.dark_theme = strings.to_lower(val, context.temp_allocator) != "light"
		case a == "--snap" && i + 1 < len(args):
			i += 1
			snap_path = args[i]
		case strings.has_prefix(a, "--snap="):
			snap_path = a[len("--snap="):]
		case:
			fmt.eprintf("Unknown option: %s\n", a)
			print_usage()
			os.exit(2)
		}
	}

	if do_check {
		if !showcase.showcase_run_check() { os.exit(1) }
		return
	}
	if do_bench {
		if !showcase.showcase_run_benchmark() { os.exit(1) }
		return
	}
	if len(snap_path) > 0 {
		if !showcase.showcase_capture_snapshot(cfg, snap_path) { os.exit(1) }
		return
	}

	if !showcase.showcase_run_gui(cfg) {
		os.exit(1)
	}
}
