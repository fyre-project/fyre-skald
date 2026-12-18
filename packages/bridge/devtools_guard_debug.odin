package fyre_bridge

// Hardened Debug-only DevTools/MCP Security Guard (`SPEC.md` §11.3):
// Completely compiled out of Release builds (when !ODIN_DEBUG) -> 0 symbols in Release binaries.

import "core:crypto"
import "core:fmt"
import "core:strings"

when !ODIN_DEBUG {
	_ :: crypto
	_ :: fmt
	_ :: strings
}

when ODIN_DEBUG {

DevTools_Security_Guard :: struct {
	bind_host:    string,
	bearer_token: string, // 256-bit cryptographically random hex token (64 hex chars)
}

devtools_is_loopback_host :: proc(host: string) -> bool {
	h := strings.trim_space(host)
	return h == "127.0.0.1" || h == "::1" || h == "[::1]" || h == "localhost"
}

devtools_guard_create :: proc(host: string, allocator := context.allocator) -> (DevTools_Security_Guard, bool) {
	if !devtools_is_loopback_host(host) {
		return {}, false
	}
	raw: [32]u8
	crypto.rand_bytes(raw[:])
	b := strings.builder_make(0, 64, allocator)
	for byte_val in raw {
		fmt.sbprintf(&b, "%02x", byte_val)
	}
	return DevTools_Security_Guard{
		bind_host    = strings.clone(strings.trim_space(host), allocator),
		bearer_token = strings.to_string(b),
	}, true
}

devtools_guard_destroy :: proc(g: ^DevTools_Security_Guard, allocator := context.allocator) {
	delete(g.bind_host, allocator)
	delete(g.bearer_token, allocator)
	g^ = {}
}

// Constant-time byte comparison to prevent timing leaks on Bearer tokens.
devtools_constant_time_eq :: proc(a, b: string) -> bool {
	if len(a) != len(b) { return false }
	diff: u8 = 0
	for i in 0 ..< len(a) {
		diff |= a[i] ~ b[i]
	}
	return diff == 0
}

// Validate an incoming HTTP request's `Origin` and `Authorization` headers (`SPEC.md` §11.3).
// Returns HTTP status code: 200 (authorized), 403 (cross-origin Origin header), 401 (missing/invalid Bearer token).
devtools_guard_authorize_request :: proc(g: ^DevTools_Security_Guard, origin_header: string, auth_header: string) -> int {
	origin := strings.trim_space(origin_header)
	if len(origin) > 0 {
		// Reject ANY cross-origin Origin header with 403 Forbidden (blocks DNS rebinding / web CSRF).
		if !is_strict_loopback_origin(origin) {
			return 403
		}
	}

	auth := strings.trim_space(auth_header)
	if !strings.has_prefix(auth, "Bearer ") {
		return 401
	}
	token := strings.trim_space(auth[len("Bearer "):])
	if !devtools_constant_time_eq(token, g.bearer_token) {
		return 401
	}
	return 200
}

@(private = "file")
is_strict_loopback_origin :: proc(origin: string) -> bool {
	return strings.has_prefix(origin, "http://127.0.0.1:") ||
	       origin == "http://127.0.0.1" ||
	       strings.has_prefix(origin, "http://[::1]:") ||
	       origin == "http://[::1]"
}

}
