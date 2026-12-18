package fyre_bridge

import "base:runtime"
import "core:strings"

vss_strip_comments :: proc(css: string, allocator := context.allocator) -> (string, bool) {
	out: C_Owned_Bytes
	st := crane_vss_strip_comments(c_bytes_from_string(css), &out)
	defer crane_bytes_free(out)
	if st != .OK { return "", false }
	return strings.clone(string(c_owned_to_slice(out)), allocator), true
}

vss_resolve_url :: proc(raw_url: string, base_url: string, allow_data := false, allocator := context.allocator) -> (string, bool) {
	out: C_Owned_Bytes
	st := crane_vss_resolve_url_ex(c_bytes_from_string(raw_url), c_bytes_from_string(base_url), allow_data, &out)
	defer crane_bytes_free(out)
	if st != .OK { return "", false }
	return strings.clone(string(c_owned_to_slice(out)), allocator), true
}

@(private = "file")
Resolve_Probe_Ctx :: struct {
	allocator: runtime.Allocator,
	cb:        Supports_Probe_Callback,
	user:      rawptr,
}

@(private = "file")
c_resolve_probe_trampoline :: proc "c" (ctx: rawptr, stmt: C_Bytes) -> bool {
	if ctx == nil { return false }
	p := (^Resolve_Probe_Ctx)(ctx)
	context = runtime.default_context()
	context.allocator = p.allocator
	if p.cb == nil { return false }
	return p.cb(p.user, string(c_bytes_to_slice(stmt)))
}

vss_resolve :: proc(
	req: ^VSS_Resolve_Request,
	probe: Supports_Probe_Callback = nil,
	probe_user: rawptr = nil,
	allocator := context.allocator,
) -> (VSS_Resolve_Result, bool) {
	enc := wire_encoder_init(allocator)
	defer wire_encoder_destroy(&enc)
	if err := wire_write_vss_resolve_request(&enc, req, allocator); err != .None {
		return {}, false
	}

	out: C_Owned_Bytes
	st: C_Status
	if probe != nil {
		pctx := Resolve_Probe_Ctx{allocator = allocator, cb = probe, user = probe_user}
		st = crane_vss_resolve(c_bytes_from_slice(enc.buf[:]), c_resolve_probe_trampoline, &pctx, &out)
	} else {
		st = crane_vss_resolve(c_bytes_from_slice(enc.buf[:]), nil, nil, &out)
	}
	defer crane_bytes_free(out)
	if st != .OK { return {}, false }

	dec := wire_decoder_init(c_owned_to_slice(out))
	res, werr := wire_read_vss_resolve_result(&dec, allocator)
	if werr != .None { return {}, false }
	return res, true
}
