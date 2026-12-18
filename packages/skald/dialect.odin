package fyre_skald

import "core:fmt"
import "core:strings"
import bridge "fyre:bridge"

DIALECT             :: "skald"
CONTENT_TYPE        :: "text/skald+vml"
LEGACY_CONTENT_TYPE :: "application/skald+vml"
VSS_MEDIA_TYPE      :: "text/skald+vss"
DOCTYPE_HEADER      :: "<!doctype skald+vml>"

// Canonical desktop device presets using ONLY SPEC.md §2.3 canonical `target` tokens
// and concrete resolved `light` / `dark` `color-scheme` (never `system`).
Desktop_Preset :: enum {
	MacOS,
	Linux,
	Windows,
	Omarchy,
}

desktop_preset_target :: proc(p: Desktop_Preset) -> string {
	switch p {
	case .MacOS:   return "macos"
	case .Linux:   return "linux"
	case .Windows: return "windows"
	case .Omarchy: return "omarchy"
	}
	return "macos"
}

desktop_preset_compositor :: proc(p: Desktop_Preset) -> string {
	switch p {
	case .MacOS:   return "quartz-moltenvk"
	case .Linux:   return "wayland-vulkan"
	case .Windows: return "dwm-vulkan"
	case .Omarchy: return "hyprland-vulkan"
	}
	return "vulkan"
}

desktop_preset_label :: proc(p: Desktop_Preset) -> string {
	switch p {
	case .MacOS:   return "macOS (MoltenVK)"
	case .Linux:   return "Linux (Vulkan)"
	case .Windows: return "Windows (Vulkan)"
	case .Omarchy: return "Omarchy (Wayland)"
	}
	return "Desktop"
}

default_host_preset :: proc() -> Desktop_Preset {
	when ODIN_OS == .Darwin {
		return .MacOS
	} else when ODIN_OS == .Windows {
		return .Windows
	} else {
		return .Linux
	}
}

build_client_profile :: proc(
	preset: Desktop_Preset,
	is_dark: bool,
	width_px: int = 1280,
	height_px: int = 800,
	scale: f32 = 2.0,
	reduced_motion := false,
	allocator := context.allocator,
) -> bridge.Client_Profile {
	scheme := "dark" if is_dark else "light"
	motion := "reduce" if reduced_motion else "no-preference"
	target := desktop_preset_target(preset)
	comp   := desktop_preset_compositor(preset)

	params := make([]bridge.Key_Value, 8, allocator)
	params[0] = {strings.clone("target", allocator), strings.clone(target, allocator)}
	params[1] = {strings.clone("color-scheme", allocator), strings.clone(scheme, allocator)}
	params[2] = {strings.clone("compositor", allocator), strings.clone(comp, allocator)}
	params[3] = {strings.clone("width", allocator), fmt.aprintf("%d", max(width_px, 320), allocator = allocator)}
	params[4] = {strings.clone("height", allocator), fmt.aprintf("%d", max(height_px, 240), allocator = allocator)}
	params[5] = {strings.clone("dpr", allocator), fmt.aprintf("%.2f", scale if scale > 0 else 1.0, allocator = allocator)}
	params[6] = {strings.clone("prefers-reduced-motion", allocator), strings.clone(motion, allocator)}
	params[7] = {strings.clone("renderer", allocator), strings.clone("skald-vulkan-1.3", allocator)}

	return bridge.Client_Profile{
		dialect    = strings.clone(DIALECT, allocator),
		media_type = strings.clone(CONTENT_TYPE, allocator),
		params     = params,
	}
}
