package fyre_bridge

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"

MAX_RESTORABLE_SESSION_BYTES :: 64 * 1024
RESTORABLE_SESSION_SCHEMA    :: u32(1)
MAX_IMAGE_DIMENSION_PX       :: 4096
MAX_FONT_BYTES               :: 16 * 1024 * 1024

ALLOWED_FONT_EXTENSIONS := [4]string{"ttf", "otf", "woff2", "ttc"}

Url_Context :: enum {
	Navigation,
	Link,
	Share,
	Image,
	Font,
	Deep_Link,
}

Url_Error :: enum {
	None = 0,
	Empty,
	Control_Character,
	Percent_Encoded_Control_Or_Backslash,
	Backslash_Not_Allowed,
	Protocol_Relative_Not_Allowed,
	Malformed_Scheme,
	Disallowed_Scheme,
	Disallowed_Data_Mime,
	Path_Traversal,
	Missing_Authority,
	Userinfo_Not_Allowed,
	Relative_Not_Allowed_In_Context,
}

url_context_from_name :: proc(raw: string) -> (Url_Context, bool) {
	s := strings.to_lower(strings.trim_space(raw), context.temp_allocator)
	switch s {
	case "navigation":                 return .Navigation, true
	case "link":                       return .Link, true
	case "share":                      return .Share, true
	case "image":                      return .Image, true
	case "font":                       return .Font, true
	case "deep_link", "deeplink", "deep-link": return .Deep_Link, true
	}
	return .Navigation, false
}

// Validates and sanitizes `raw_url` for the given `Url_Context` per `SPEC.md` §5.3 & `fyre-tck`.
sanitize_url :: proc(raw_url: string, ctx: Url_Context) -> (string, Url_Error) {
	for i in 0 ..< len(raw_url) {
		b := raw_url[i]
		if b < 0x20 || b == 0x7F {
			return "", .Control_Character
		}
	}

	trimmed := strings.trim_space(raw_url)
	if len(trimmed) == 0 {
		return "", .Empty
	}
	if strings.contains_rune(trimmed, '\\') {
		return "", .Backslash_Not_Allowed
	}
	if contains_forbidden_percent_escape(trimmed) {
		return "", .Percent_Encoded_Control_Or_Backslash
	}
	if strings.has_prefix(trimmed, "//") {
		return "", .Protocol_Relative_Not_Allowed
	}
	if trimmed[0] == ':' {
		return "", .Malformed_Scheme
	}

	if trimmed[0] == '/' {
		if has_dot_segment_traversal(trimmed) {
			return "", .Path_Traversal
		}
		switch ctx {
		case .Navigation, .Link, .Image, .Font:
			return trimmed, .None
		case .Share, .Deep_Link:
			return "", .Relative_Not_Allowed_In_Context
		}
	}

	colon_idx := strings.index_byte(trimmed, ':')
	if colon_idx <= 0 {
		return "", .Malformed_Scheme
	}
	raw_scheme := trimmed[:colon_idx]
	if !is_valid_scheme(raw_scheme) {
		return "", .Malformed_Scheme
	}
	scheme := strings.to_lower(raw_scheme, context.temp_allocator)
	rest := trimmed[colon_idx + 1:]

	switch scheme {
	case "http", "https":
		if err := validate_hierarchical_authority_and_path(rest); err != .None {
			return "", err
		}
		return trimmed, .None
	case "fyre":
		if err := validate_hierarchical_authority_and_path(rest); err != .None {
			return "", err
		}
		switch ctx {
		case .Navigation, .Deep_Link:
			return trimmed, .None
		case .Link, .Share, .Image, .Font:
			return "", .Disallowed_Scheme
		}
	case "mailto", "tel":
		if len(strings.trim_space(rest)) == 0 {
			return "", .Missing_Authority
		}
		if ctx == .Link {
			return trimmed, .None
		}
		return "", .Disallowed_Scheme
	case "data":
		return validate_data_url(trimmed, rest, ctx)
	case:
		return "", .Disallowed_Scheme
	}
	return "", .Disallowed_Scheme
}

@(private = "file")
is_valid_scheme :: proc(s: string) -> bool {
	if len(s) == 0 { return false }
	first := s[0]
	if !((first >= 'a' && first <= 'z') || (first >= 'A' && first <= 'Z')) {
		return false
	}
	for i in 1 ..< len(s) {
		b := s[i]
		ok := (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') ||
		      (b >= '0' && b <= '9') || b == '+' || b == '-' || b == '.'
		if !ok { return false }
	}
	return true
}

@(private = "file")
hex_nibble :: proc(b: u8) -> (u8, bool) {
	switch {
	case b >= '0' && b <= '9': return b - '0', true
	case b >= 'a' && b <= 'f': return b - 'a' + 10, true
	case b >= 'A' && b <= 'F': return b - 'A' + 10, true
	}
	return 0, false
}

@(private = "file")
contains_forbidden_percent_escape :: proc(s: string) -> bool {
	i := 0
	for i + 2 < len(s) {
		if s[i] == '%' {
			hi, ok1 := hex_nibble(s[i + 1])
			lo, ok2 := hex_nibble(s[i + 2])
			if ok1 && ok2 {
				dec := (hi << 4) | lo
				if dec < 0x20 || dec == 0x7F || dec == '\\' {
					return true
				}
				i += 3
				continue
			}
		}
		i += 1
	}
	return false
}

@(private = "file")
validate_hierarchical_authority_and_path :: proc(rest: string) -> Url_Error {
	if !strings.has_prefix(rest, "//") {
		return .Missing_Authority
	}
	after := rest[2:]
	cut := len(after)
	for i in 0 ..< len(after) {
		if after[i] == '/' || after[i] == '?' || after[i] == '#' {
			cut = i
			break
		}
	}
	authority := after[:cut]
	path_and_more := after[cut:]
	if len(authority) == 0 {
		return .Missing_Authority
	}
	if strings.contains_rune(authority, '@') {
		return .Userinfo_Not_Allowed
	}
	if has_dot_segment_traversal(path_and_more) {
		return .Path_Traversal
	}
	return .None
}

@(private = "file")
has_dot_segment_traversal :: proc(path_and_more: string) -> bool {
	cut := len(path_and_more)
	for i in 0 ..< len(path_and_more) {
		if path_and_more[i] == '?' || path_and_more[i] == '#' {
			cut = i
			break
		}
	}
	path_only := path_and_more[:cut]
	it := path_only
	for seg in strings.split_iterator(&it, "/") {
		dec := percent_decode_ascii(seg, context.temp_allocator)
		if dec == "." || dec == ".." {
			return true
		}
	}
	return false
}

@(private = "file")
percent_decode_ascii :: proc(seg: string, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(0, len(seg), allocator)
	i := 0
	for i < len(seg) {
		if seg[i] == '%' && i + 2 < len(seg) {
			hi, ok1 := hex_nibble(seg[i + 1])
			lo, ok2 := hex_nibble(seg[i + 2])
			if ok1 && ok2 {
				val := (hi << 4) | lo
				if val < 0x80 {
					strings.write_byte(&b, val)
					i += 3
					continue
				}
			}
		}
		strings.write_byte(&b, seg[i])
		i += 1
	}
	return strings.to_string(b)
}

@(private = "file")
validate_data_url :: proc(full_url: string, rest: string, ctx: Url_Context) -> (string, Url_Error) {
	comma := strings.index_byte(rest, ',')
	if comma <= 0 {
		return "", .Disallowed_Data_Mime
	}
	meta := rest[:comma]
	semi := strings.index_byte(meta, ';')
	raw_mime := meta if semi < 0 else meta[:semi]
	mime := strings.to_lower(strings.trim_space(raw_mime), context.temp_allocator)

	// Explicitly forbid active/scriptable SVG & HTML payloads in every context.
	if mime == "text/html" || mime == "image/svg+xml" || strings.contains(mime, "svg") || strings.contains(mime, "html") {
		return "", .Disallowed_Data_Mime
	}

	switch ctx {
	case .Image:
		switch mime {
		case "image/png", "image/jpeg", "image/jpg", "image/webp", "image/gif", "image/bmp":
			return full_url, .None
		}
		return "", .Disallowed_Data_Mime
	case .Font:
		switch mime {
		case "font/ttf", "font/otf", "font/woff2", "font/collection",
		     "application/font-sfnt", "application/x-font-ttf", "application/x-font-otf":
			return full_url, .None
		}
		return "", .Disallowed_Data_Mime
	case .Navigation, .Link, .Share, .Deep_Link:
		return "", .Disallowed_Scheme
	}
	return "", .Disallowed_Scheme
}

// Canonical origin key (`scheme://host[:port]`) for Tier 1 & Tier 2 lifecycle isolation (`SPEC.md` §9.3).
canonical_origin :: proc(raw_url: string, allocator := context.allocator) -> string {
	trimmed := strings.trim_space(raw_url)
	if len(trimmed) == 0 || trimmed[0] == '/' {
		return strings.clone("https://fyre.local", allocator)
	}
	sep := strings.index(trimmed, "://")
	if sep <= 0 {
		return strings.clone("https://fyre.local", allocator)
	}
	scheme := strings.to_lower(trimmed[:sep], context.temp_allocator)
	after := trimmed[sep + 3:]
	cut := len(after)
	for i in 0 ..< len(after) {
		if after[i] == '/' || after[i] == '?' || after[i] == '#' {
			cut = i
			break
		}
	}
	host := strings.to_lower(after[:cut], context.temp_allocator)
	if len(host) == 0 {
		return strings.clone("https://fyre.local", allocator)
	}
	return fmt.aprintf("%s://%s", scheme, host, allocator = allocator)
}

// Validates a font extension against the canonical allowlist (rejects path separators, NULs, etc.).
is_allowed_font_extension :: proc(ext: string) -> bool {
	if len(ext) == 0 { return false }
	for i in 0 ..< len(ext) {
		b := ext[i]
		if b < 0x20 || b == 0x7F || b == '/' || b == '\\' || b == '.' {
			return false
		}
	}
	lower := strings.to_lower(ext, context.temp_allocator)
	for allowed in ALLOWED_FONT_EXTENSIONS {
		if lower == allowed {
			return true
		}
	}
	return false
}

Font_Binary_Kind :: enum {
	Unknown,
	SFNT_TTF,
	SFNT_OTF,
	SFNT_TTC,
	WOFF,
	WOFF2,
}

detect_font_binary_kind :: proc(data: []u8) -> Font_Binary_Kind {
	if len(data) < 4 { return .Unknown }
	b0, b1, b2, b3 := data[0], data[1], data[2], data[3]
	// TrueType / OpenType SFNT
	if (b0 == 0x00 && b1 == 0x01 && b2 == 0x00 && b3 == 0x00) ||
	   (b0 == 't' && b1 == 'r' && b2 == 'u' && b3 == 'e') {
		return .SFNT_TTF
	}
	if b0 == 'O' && b1 == 'T' && b2 == 'T' && b3 == 'O' {
		return .SFNT_OTF
	}
	if b0 == 't' && b1 == 't' && b2 == 'c' && b3 == 'f' {
		return .SFNT_TTC
	}
	if b0 == 'w' && b1 == 'O' && b2 == 'F' && b3 == 'F' {
		return .WOFF
	}
	if b0 == 'w' && b1 == 'O' && b2 == 'F' && b3 == '2' {
		return .WOFF2
	}
	return .Unknown
}

// Pre-decode PNG/JPEG/GIF/BMP header dimension check BEFORE allocating pixel buffers (`SPEC.md` §10.1).
// Returns (width, height, ok) where ok=false if corrupt or exceeds max_dim x max_dim.
validate_image_header_bounds :: proc(data: []u8, max_dim := MAX_IMAGE_DIMENSION_PX) -> (w: int, h: int, ok: bool) {
	if len(data) < 10 { return 0, 0, false }

	// PNG: 8-byte signature + 4-byte IHDR length + "IHDR" + 4-byte BE width + 4-byte BE height
	if len(data) >= 24 &&
	   data[0] == 0x89 && data[1] == 'P' && data[2] == 'N' && data[3] == 'G' &&
	   data[4] == 0x0D && data[5] == 0x0A && data[6] == 0x1A && data[7] == 0x0A &&
	   data[12] == 'I' && data[13] == 'H' && data[14] == 'D' && data[15] == 'R' {
		w = int(u32(data[16]) << 24 | u32(data[17]) << 16 | u32(data[18]) << 8 | u32(data[19]))
		h = int(u32(data[20]) << 24 | u32(data[21]) << 16 | u32(data[22]) << 8 | u32(data[23]))
		return w, h, w > 0 && h > 0 && w <= max_dim && h <= max_dim
	}

	// GIF87a / GIF89a
	if len(data) >= 10 && data[0] == 'G' && data[1] == 'I' && data[2] == 'F' && data[3] == '8' {
		w = int(u16(data[6]) | (u16(data[7]) << 8))
		h = int(u16(data[8]) | (u16(data[9]) << 8))
		return w, h, w > 0 && h > 0 && w <= max_dim && h <= max_dim
	}

	// BMP
	if len(data) >= 26 && data[0] == 'B' && data[1] == 'M' {
		w_i32 := i32(u32(data[18]) | (u32(data[19]) << 8) | (u32(data[20]) << 16) | (u32(data[21]) << 24))
		h_i32 := i32(u32(data[22]) | (u32(data[23]) << 8) | (u32(data[24]) << 16) | (u32(data[25]) << 24))
		w = int(abs(w_i32))
		h = int(abs(h_i32))
		return w, h, w > 0 && h > 0 && w <= max_dim && h <= max_dim
	}

	// JPEG SOF0..SOF2
	if len(data) >= 4 && data[0] == 0xFF && data[1] == 0xD8 {
		i := 2
		for i + 9 < len(data) {
			if data[i] != 0xFF { i += 1; continue }
			for i < len(data) && data[i] == 0xFF { i += 1 }
			if i >= len(data) { break }
			marker := data[i]
			i += 1
			if marker == 0xD9 || marker == 0xDA { break }
			if i + 2 > len(data) { break }
			seg_len := int(u16(data[i]) << 8 | u16(data[i + 1]))
			if seg_len < 2 || i + seg_len > len(data) { break }
			if (marker >= 0xC0 && marker <= 0xC3) || (marker >= 0xC5 && marker <= 0xC7) ||
			   (marker >= 0xC9 && marker <= 0xCB) || (marker >= 0xCD && marker <= 0xCF) {
				if seg_len >= 7 {
					h = int(u16(data[i + 3]) << 8 | u16(data[i + 4]))
					w = int(u16(data[i + 5]) << 8 | u16(data[i + 6]))
					return w, h, w > 0 && h > 0 && w <= max_dim && h <= max_dim
				}
			}
			i += seg_len
		}
	}

	return 0, 0, false
}

// Strict SafeAttributes numeric parser (`SPEC.md` §5.3 — rejects NaN, +/-Inf, hex floats).
parse_safe_f64 :: proc(raw: string) -> (f64, bool) {
	s := strings.trim_space(raw)
	if len(s) == 0 { return 0, false }
	lower := strings.to_lower(s, context.temp_allocator)
	if strings.contains(lower, "nan") || strings.contains(lower, "inf") || strings.has_prefix(lower, "0x") || strings.has_prefix(lower, "-0x") || strings.has_prefix(lower, "+0x") {
		return 0, false
	}
	v, ok := strconv.parse_f64(s)
	if !ok || math.is_nan(v) || math.is_inf(v, 0) {
		return 0, false
	}
	return v, true
}

// Presence boolean (`disabled`, `checked`, `selected`, `readonly`): false ONLY for exact `"false"` or `"0"`.
parse_presence_bool :: proc(raw: string) -> bool {
	return raw != "false" && raw != "0"
}

// Explicit-value boolean (`isOn`, `isPresented`, `isExpanded`, `aria-*`): only `"true"`/`"1"` or `"false"`/`"0"`.
parse_explicit_bool :: proc(raw: string) -> (val: bool, ok: bool) {
	s := strings.trim_space(raw)
	switch s {
	case "true", "1":  return true, true
	case "false", "0": return false, true
	}
	return false, false
}

// Validate JSON string (UTF-8 + valid JSON grammar + finite numbers) for `CustomEvent` (`FYRE-EVT-001`).
validate_json_payload :: proc(raw: string) -> bool {
	if len(raw) == 0 { return true }
	val, err := json.parse_string(raw, .JSON5, false, context.temp_allocator)
	if err != .None { return false }
	// Check for strict JSON (no NaN/Infinity tokens which JSON5 might allow)
	lower := strings.to_lower(raw, context.temp_allocator)
	_ = val
	if strings.contains(lower, "nan") || strings.contains(lower, "infinity") {
		// Re-parse strictly under standard RFC 8259 JSON
		_, serr := json.parse_string(raw, .JSON, false, context.temp_allocator)
		return serr == .None
	}
	_, serr := json.parse_string(raw, .JSON, false, context.temp_allocator)
	return serr == .None
}

// Restorable session state (`SPEC.md` §4.4 / §9.2 — hard 64 KiB cap, schemaVersion=1, http/https URL check).
Restorable_Session_State :: struct {
	schema_version: u32,
	current_url:    string,
	history_urls:   []string,
	history_index:  int,
}

encode_restorable_session_state :: proc(state: Restorable_Session_State, allocator := context.allocator) -> (string, bool) {
	if _, err := sanitize_url(state.current_url, .Share); err != .None {
		// Allow relative or fyre:// if local showcase, otherwise require http/https per §4.4
		if !strings.has_prefix(state.current_url, "http://") && !strings.has_prefix(state.current_url, "https://") {
			return "", false
		}
	}
	b := strings.builder_make(0, 256, allocator)
	strings.write_string(&b, `{"schemaVersion":`)
	fmt.sbprintf(&b, "%d", RESTORABLE_SESSION_SCHEMA)
	strings.write_string(&b, `,"currentUrl":`)
	write_json_escaped_string(&b, state.current_url)
	strings.write_string(&b, `,"historyIndex":`)
	fmt.sbprintf(&b, "%d", state.history_index)
	strings.write_string(&b, `,"historyUrls":[`)
	for u, i in state.history_urls {
		if i > 0 { strings.write_byte(&b, ',') }
		write_json_escaped_string(&b, u)
	}
	strings.write_string(&b, `]}`)
	out := strings.to_string(b)
	if len(out) > MAX_RESTORABLE_SESSION_BYTES {
		delete(out, allocator)
		return "", false
	}
	return out, true
}

decode_restorable_session_state :: proc(raw_json: string, allocator := context.allocator) -> (Restorable_Session_State, bool) {
	if len(raw_json) == 0 || len(raw_json) > MAX_RESTORABLE_SESSION_BYTES {
		return {}, false
	}
	parsed, err := json.parse_string(raw_json, .JSON, false, context.temp_allocator)
	if err != .None { return {}, false }
	obj, is_obj := parsed.(json.Object)
	if !is_obj { return {}, false }

	sv_val, has_sv := obj["schemaVersion"]
	if !has_sv { return {}, false }
	sv_ok := false
	sv_num: u32
	switch v in sv_val {
	case json.Integer: sv_num = u32(v); sv_ok = true
	case json.Float:   sv_num = u32(v); sv_ok = true
	case json.Null, json.Boolean, json.String, json.Array, json.Object:
	}
	if !sv_ok || sv_num != RESTORABLE_SESSION_SCHEMA { return {}, false }

	cur_val, has_cur := obj["currentUrl"]
	if !has_cur { return {}, false }
	cur_str, is_str := cur_val.(json.String)
	if !is_str { return {}, false }
	if _, uerr := sanitize_url(cur_str, .Share); uerr != .None {
		return {}, false
	}

	hist_idx := 0
	if hi_val, has_hi := obj["historyIndex"]; has_hi {
		switch v in hi_val {
		case json.Integer: hist_idx = int(v)
		case json.Float:   hist_idx = int(v)
		case json.Null, json.Boolean, json.String, json.Array, json.Object:
		}
	}

	hist_urls := make([dynamic]string, 0, 8, allocator)
	if hu_val, has_hu := obj["historyUrls"]; has_hu {
		if arr, is_arr := hu_val.(json.Array); is_arr {
			for item in arr {
				s, ok := item.(json.String)
				if !ok { continue }
				if _, uerr := sanitize_url(s, .Share); uerr != .None {
					for prev in hist_urls { delete(prev, allocator) }
					delete(hist_urls)
					return {}, false
				}
				append(&hist_urls, strings.clone(s, allocator))
			}
		}
	}

	return Restorable_Session_State{
		schema_version = sv_num,
		current_url    = strings.clone(cur_str, allocator),
		history_urls   = hist_urls[:],
		history_index  = hist_idx,
	}, true
}

restorable_session_state_destroy :: proc(s: ^Restorable_Session_State, allocator := context.allocator) {
	delete(s.current_url, allocator)
	free_string_slice(s.history_urls, allocator)
	s^ = {}
}

write_json_escaped_string :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for i in 0 ..< len(s) {
		ch := s[i]
		switch ch {
		case '"':  strings.write_string(b, `\"`)
		case '\\': strings.write_string(b, `\\`)
		case '\n': strings.write_string(b, `\n`)
		case '\r': strings.write_string(b, `\r`)
		case '\t': strings.write_string(b, `\t`)
		case 0x00 ..= 0x08, 0x0B, 0x0C, 0x0E ..= 0x1F:
			fmt.sbprintf(b, `\u%04x`, ch)
		case:
			strings.write_byte(b, ch)
		}
	}
	strings.write_byte(b, '"')
}
