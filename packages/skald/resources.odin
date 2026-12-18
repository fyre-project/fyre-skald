package fyre_skald

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import bridge "fyre:bridge"
import sk "gui:skald"
import stbi "vendor:stb/image"

// ---- Font Registry (`SPEC.md` §10.1 — `CRANE_EVENT_FONT_FACE`, `16 MiB` cap, `FYRE-FONT-001/002`) ----

Registered_Font_Entry :: struct {
	family:       string,
	weight:       u16,
	style:        bridge.Font_Style,
	raw_bytes:    []u8,
	gpu_handle:   sk.Font,
	gpu_loaded:   bool,
}

Font_Registry :: struct {
	allocator:       runtime.Allocator,
	mutex:           sync.Mutex,
	fonts:           map[string]Registered_Font_Entry,
	mono_font:       sk.Font,
	mono_attempted:  bool,
	mono_bytes:      []u8,
}

font_registry_init :: proc(r: ^Font_Registry, allocator := context.allocator) {
	r^ = Font_Registry{
		allocator = allocator,
		fonts     = make(map[string]Registered_Font_Entry, 16, allocator),
	}
}

font_registry_destroy :: proc(r: ^Font_Registry) {
	sync.mutex_lock(&r.mutex)
	defer sync.mutex_unlock(&r.mutex)
	for k, &f in r.fonts {
		delete(k, r.allocator)
		delete(f.family, r.allocator)
		delete(f.raw_bytes, r.allocator)
	}
	delete(r.fonts)
	delete(r.mono_bytes, r.allocator)
}

// Register a binary `@font-face` / `<FontFace>` payload (`SPEC.md` §10.1):
// - Enforces `16 MiB` size cap (`FYRE-FONT-001`)
// - Detects un-decoded WOFF/WOFF2 container bytes (`FYRE-FONT-002`)
// - Validates URL & extension allowlist when `src_url` is present (`FYRE-FONT-001`)
// - Uploads SFNT TTF/OTF/TTC directly to Skald's `runa` GPU text engine when `renderer != nil`
font_registry_register_payload :: proc(
	r: ^Font_Registry,
	payload: bridge.Font_Face_Payload,
	diag: ^Diagnostics_Hub = nil,
	renderer: ^sk.Renderer = nil,
) -> (ok: bool, err_code: string) {
	if len(strings.trim_space(payload.family)) == 0 {
		if diag != nil {
			diagnostics_emit(diag, bridge.DIAG_FONT_LOAD_FAILED, .Warning, "media",
				"FontFace missing required family name.")
		}
		return false, bridge.DIAG_FONT_LOAD_FAILED
	}

	if src, has_src := payload.src_url.?; has_src && len(src) > 0 {
		if _, uerr := bridge.sanitize_url(src, .Font); uerr != .None {
			if diag != nil {
				diagnostics_emit(diag, bridge.DIAG_FONT_LOAD_FAILED, .Warning, "media",
					fmt.tprintf("Rejected unsafe font src URL '%s'.", src))
			}
			return false, bridge.DIAG_FONT_LOAD_FAILED
		}
		// Validate non-data URL extension against canonical allowlist
		if !strings.has_prefix(strings.to_lower(src, context.temp_allocator), "data:") {
			path_only := src
			if q := strings.index_any(path_only, "?#"); q >= 0 {
				path_only = path_only[:q]
			}
			ext := strings.trim_prefix(filepath.ext(path_only), ".")
			if len(ext) > 0 && !bridge.is_allowed_font_extension(ext) {
				if diag != nil {
					diagnostics_emit(diag, bridge.DIAG_FONT_LOAD_FAILED, .Warning, "media",
						fmt.tprintf("Disallowed font file extension '.%s' for '%s'.", ext, payload.family))
				}
				return false, bridge.DIAG_FONT_LOAD_FAILED
			}
		}
	}

	raw, has_bytes := payload.font_bytes.?
	if !has_bytes || len(raw) == 0 {
		if diag != nil {
			diagnostics_emit(diag, bridge.DIAG_FONT_LOAD_FAILED, .Warning, "media",
				fmt.tprintf("FontFace '%s' has no binary font_bytes payload.", payload.family))
		}
		return false, bridge.DIAG_FONT_LOAD_FAILED
	}

	if len(raw) > bridge.MAX_FONT_BYTES {
		if diag != nil {
			diagnostics_emit(diag, bridge.DIAG_FONT_LOAD_FAILED, .Warning, "media",
				fmt.tprintf("FontFace '%s' exceeds 16 MiB cap (%d bytes).", payload.family, len(raw)))
		}
		return false, bridge.DIAG_FONT_LOAD_FAILED
	}

	bin_kind := bridge.detect_font_binary_kind(raw)
	switch bin_kind {
	case .WOFF, .WOFF2:
		if diag != nil {
			diagnostics_emit(diag, bridge.DIAG_FONT_UNDECODED_WOFF, .Warning, "media",
				fmt.tprintf("FontFace '%s' received un-decoded WOFF/WOFF2 container bytes; serve SFNT (.ttf/.otf/.ttc) or decode in Crane.", payload.family))
		}
		return false, bridge.DIAG_FONT_UNDECODED_WOFF
	case .Unknown:
		if diag != nil {
			diagnostics_emit(diag, bridge.DIAG_FONT_LOAD_FAILED, .Warning, "media",
				fmt.tprintf("FontFace '%s' has unrecognized or corrupt SFNT magic bytes.", payload.family))
		}
		return false, bridge.DIAG_FONT_LOAD_FAILED
	case .SFNT_TTF, .SFNT_OTF, .SFNT_TTC:
	}

	sync.mutex_lock(&r.mutex)
	defer sync.mutex_unlock(&r.mutex)

	if payload.family in r.fonts {
		old_k, old_f := delete_key(&r.fonts, payload.family)
		delete(old_k, r.allocator)
		delete(old_f.family, r.allocator)
		delete(old_f.raw_bytes, r.allocator)
	}

	copied := make([]u8, len(raw), r.allocator)
	copy(copied, raw)

	handle: sk.Font = 0
	loaded := false
	if renderer != nil {
		h := sk.font_load(renderer, payload.family, copied)
		if int(h) >= 0 {
			handle = h
			loaded = true
		}
	}

	r.fonts[strings.clone(payload.family, r.allocator)] = Registered_Font_Entry{
		family     = strings.clone(payload.family, r.allocator),
		weight     = payload.weight,
		style      = payload.style,
		raw_bytes  = copied,
		gpu_handle = handle,
		gpu_loaded = loaded,
	}
	return true, ""
}

// Resolve a custom font handle (uploading pending SFNT bytes lazily once the Skald GPU renderer exists).
font_registry_resolve :: proc(r: ^Font_Registry, family: string, renderer: ^sk.Renderer) -> (sk.Font, bool) {
	sync.mutex_lock(&r.mutex)
	defer sync.mutex_unlock(&r.mutex)
	entry, ok := &r.fonts[family]
	if !ok { return 0, false }
	if !entry.gpu_loaded && renderer != nil && len(entry.raw_bytes) > 0 {
		h := sk.font_load(renderer, entry.family, entry.raw_bytes)
		if int(h) >= 0 {
			entry.gpu_handle = h
			entry.gpu_loaded = true
		}
	}
	return entry.gpu_handle, entry.gpu_loaded
}

font_registry_count :: proc(r: ^Font_Registry) -> int {
	sync.mutex_lock(&r.mutex)
	defer sync.mutex_unlock(&r.mutex)
	return len(r.fonts)
}

// Load a true OS monospace TTF/OTF font into Skald for `<CodeBlock>` and the 3-tab Source Inspector (`SPEC.md` §10.5).
font_registry_monospace :: proc(r: ^Font_Registry, renderer: ^sk.Renderer) -> sk.Font {
	if r == nil || renderer == nil { return 0 }
	sync.mutex_lock(&r.mutex)
	defer sync.mutex_unlock(&r.mutex)
	if r.mono_attempted {
		return r.mono_font
	}
	r.mono_attempted = true

	candidates := [?]string{
		// macOS true monospace faces
		"/System/Library/Fonts/SFNSMono.ttf",
		"/System/Library/Fonts/Supplemental/Andale Mono.ttf",
		"/System/Library/Fonts/Supplemental/Courier New.ttf",
		// Linux monospace faces
		"/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
		"/usr/share/fonts/TTF/DejaVuSansMono.ttf",
		"/usr/share/fonts/truetype/liberation/LiberationMono-Regular.ttf",
		// Windows monospace
		"C:\\Windows\\Fonts\\consola.ttf",
	}

	for path in candidates {
		data, err := os.read_entire_file(path, r.allocator)
		if err != nil || len(data) == 0 { continue }
		h := sk.font_load(renderer, "fyre-monospace", data)
		if int(h) >= 0 {
			r.mono_bytes = data
			r.mono_font = h
			return h
		}
		delete(data, r.allocator)
	}
	return 0
}

// ---- Image & Asset Registry (`SPEC.md` §10.1 — pre-decode 4096x4096 cap & deterministic GPU eviction) ----

Decoded_Image_Asset :: struct {
	name:         string,
	width:        u32,
	height:       u32,
	rgba:         []u8,
	gpu_uploaded: bool,
}

Image_Registry :: struct {
	allocator:       runtime.Allocator,
	mutex:           sync.Mutex,
	raw_assets:      map[string][]u8,
	decoded:         map[string]Decoded_Image_Asset,
	pending_release: [dynamic]string,
}

image_registry_init :: proc(r: ^Image_Registry, allocator := context.allocator) {
	r^ = Image_Registry{
		allocator       = allocator,
		raw_assets      = make(map[string][]u8, 16, allocator),
		decoded         = make(map[string]Decoded_Image_Asset, 16, allocator),
		pending_release = make([dynamic]string, 0, 8, allocator),
	}
}

image_registry_destroy :: proc(r: ^Image_Registry, renderer: ^sk.Renderer = nil) {
	sync.mutex_lock(&r.mutex)
	defer sync.mutex_unlock(&r.mutex)
	for k, bytes in r.raw_assets {
		delete(k, r.allocator)
		delete(bytes, r.allocator)
	}
	delete(r.raw_assets)
	for k, &img in r.decoded {
		if img.gpu_uploaded && renderer != nil {
			_ = sk.image_release(renderer, img.name)
		}
		delete(k, r.allocator)
		delete(img.name, r.allocator)
		delete(img.rgba, r.allocator)
	}
	delete(r.decoded)
	for name in r.pending_release {
		if renderer != nil {
			_ = sk.image_release(renderer, name)
		}
		delete(name, r.allocator)
	}
	delete(r.pending_release)
}

image_registry_register_static :: proc(r: ^Image_Registry, name: string, bytes: []u8) {
	sync.mutex_lock(&r.mutex)
	defer sync.mutex_unlock(&r.mutex)
	if name in r.raw_assets {
		k, prev := delete_key(&r.raw_assets, name)
		delete(k, r.allocator)
		delete(prev, r.allocator)
	}
	copied := make([]u8, len(bytes), r.allocator)
	copy(copied, bytes)
	r.raw_assets[strings.clone(name, r.allocator)] = copied
}

image_registry_has_asset :: proc(r: ^Image_Registry, name: string) -> bool {
	sync.mutex_lock(&r.mutex)
	defer sync.mutex_unlock(&r.mutex)
	if name in r.decoded || name in r.raw_assets { return true }
	trimmed := strings.trim_prefix(name, "/assets/")
	return trimmed in r.decoded || trimmed in r.raw_assets
}

// Decode raster bytes with MANDATORY pre-decode `<= 4,096 x 4,096` header bounds check (`SPEC.md` §10.1).
// Prevents image-bomb OOMs BEFORE `stbi.load_from_memory` allocates a single pixel!
image_registry_decode_checked :: proc(
	r: ^Image_Registry,
	key: string,
	raw_bytes: []u8,
	diag: ^Diagnostics_Hub = nil,
) -> (w: u32, h: u32, ok: bool) {
	bw, bh, bounds_ok := bridge.validate_image_header_bounds(raw_bytes, bridge.MAX_IMAGE_DIMENSION_PX)
	if !bounds_ok {
		if diag != nil {
			diagnostics_emit(diag, bridge.DIAG_ATTR_SANITIZED, .Warning, "media",
				fmt.tprintf("Rejected image '%s' pre-decode (%dx%d exceeds 4096x4096 or corrupt header).", key, bw, bh))
		}
		return 0, 0, false
	}

	iw, ih, comp: c.int
	pixels := stbi.load_from_memory(raw_data(raw_bytes), c.int(len(raw_bytes)), &iw, &ih, &comp, 4)
	if pixels == nil || iw <= 0 || ih <= 0 || int(iw) > bridge.MAX_IMAGE_DIMENSION_PX || int(ih) > bridge.MAX_IMAGE_DIMENSION_PX {
		if pixels != nil { stbi.image_free(pixels) }
		return 0, 0, false
	}
	defer stbi.image_free(pixels)

	byte_len := int(iw) * int(ih) * 4
	rgba := make([]u8, byte_len, r.allocator)
	copy(rgba, pixels[:byte_len])

	sync.mutex_lock(&r.mutex)
	defer sync.mutex_unlock(&r.mutex)
	if key in r.decoded {
		old_k, old_d := delete_key(&r.decoded, key)
		if old_d.gpu_uploaded {
			append(&r.pending_release, strings.clone(old_d.name, r.allocator))
		}
		delete(old_k, r.allocator)
		delete(old_d.name, r.allocator)
		delete(old_d.rgba, r.allocator)
	}
	r.decoded[strings.clone(key, r.allocator)] = Decoded_Image_Asset{
		name         = strings.clone(key, r.allocator),
		width        = u32(iw),
		height       = u32(ih),
		rgba         = rgba,
		gpu_uploaded = false,
	}
	return u32(iw), u32(ih), true
}

// Ensure an asset is decoded & uploaded to Skald's GPU image cache; returns synthetic image key.
image_registry_ensure_gpu :: proc(r: ^Image_Registry, raw_key: string, renderer: ^sk.Renderer, diag: ^Diagnostics_Hub = nil) -> (gpu_name: string, ok: bool) {
	if r == nil { return "", false }
	key := strings.trim_prefix(raw_key, "/assets/")

	sync.mutex_lock(&r.mutex)
	if entry, found := &r.decoded[key]; found {
		if !entry.gpu_uploaded && renderer != nil && len(entry.rgba) > 0 {
			if sk.image_load_pixels(renderer, entry.name, entry.width, entry.height, entry.rgba) {
				entry.gpu_uploaded = true
			}
		}
		name := entry.name
		sync.mutex_unlock(&r.mutex)
		return name, true
	}
	raw_copy: []u8
	has_raw := false
	if bytes, found := r.raw_assets[key]; found {
		raw_copy = make([]u8, len(bytes), context.temp_allocator)
		copy(raw_copy, bytes)
		has_raw = true
	}
	sync.mutex_unlock(&r.mutex)

	if !has_raw { return "", false }
	if _, _, dok := image_registry_decode_checked(r, key, raw_copy, diag); !dok {
		return "", false
	}

	sync.mutex_lock(&r.mutex)
	defer sync.mutex_unlock(&r.mutex)
	if entry, found := &r.decoded[key]; found {
		if !entry.gpu_uploaded && renderer != nil && len(entry.rgba) > 0 {
			if sk.image_load_pixels(renderer, entry.name, entry.width, entry.height, entry.rgba) {
				entry.gpu_uploaded = true
			}
		}
		return entry.name, true
	}
	return "", false
}

// Deterministic GPU texture eviction called strictly OUTSIDE locked render passes (`SPEC.md` §4.3).
image_registry_flush_evictions :: proc(r: ^Image_Registry, renderer: ^sk.Renderer) {
	if r == nil || renderer == nil { return }
	sync.mutex_lock(&r.mutex)
	defer sync.mutex_unlock(&r.mutex)
	for name in r.pending_release {
		_ = sk.image_release(renderer, name)
		delete(name, r.allocator)
	}
	clear(&r.pending_release)
}

image_registry_queue_release :: proc(r: ^Image_Registry, raw_key: string) {
	key := strings.trim_prefix(raw_key, "/assets/")
	sync.mutex_lock(&r.mutex)
	defer sync.mutex_unlock(&r.mutex)
	if key in r.decoded {
		old_k, old_d := delete_key(&r.decoded, key)
		if old_d.gpu_uploaded {
			append(&r.pending_release, strings.clone(old_d.name, r.allocator))
		}
		delete(old_k, r.allocator)
		delete(old_d.name, r.allocator)
		delete(old_d.rgba, r.allocator)
	}
}
