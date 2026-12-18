package fyre_bridge

import "base:runtime"
import "core:strings"
import "core:sync"

// ============================================================================
// Stateless VML / Accept / Wire-to-JSON Wrappers (delegating to crane-mock v0.3.0)
// ============================================================================

vml_parse_raw :: proc(vml: string, next_node_id: ^Node_ID, allocator := context.allocator) -> (node: Subtree_Node, err_msg: string, ok: bool) {
	out_wire: C_Owned_Bytes
	out_err: C_Owned_Bytes
	st := crane_vml_parse(c_bytes_from_string(vml), next_node_id, false, &out_wire, &out_err)
	defer crane_bytes_free(out_wire)
	defer crane_bytes_free(out_err)
	if st != .OK {
		return {}, strings.clone(string(c_owned_to_slice(out_err)), allocator), false
	}
	dec := wire_decoder_init(c_owned_to_slice(out_wire))
	n, werr := wire_read_subtree_node(&dec, allocator)
	if werr != .None {
		return {}, strings.clone("Failed to decode parsed VML SubtreeNode", allocator), false
	}
	return n, "", true
}

vml_parse_envelope :: proc(vml: string, next_node_id: ^Node_ID, allocator := context.allocator) -> (env: Envelope_Result, err_msg: string, ok: bool) {
	out_wire: C_Owned_Bytes
	out_err: C_Owned_Bytes
	st := crane_vml_parse(c_bytes_from_string(vml), next_node_id, true, &out_wire, &out_err)
	defer crane_bytes_free(out_wire)
	defer crane_bytes_free(out_err)
	if st != .OK {
		return {}, strings.clone(string(c_owned_to_slice(out_err)), allocator), false
	}
	dec := wire_decoder_init(c_owned_to_slice(out_wire))
	res, werr := wire_read_envelope_result(&dec, allocator)
	if werr != .None {
		return {}, strings.clone("Failed to decode VML EnvelopeResult", allocator), false
	}
	return res, "", true
}

vml_serialize :: proc(root: ^Subtree_Node, allocator := context.allocator) -> (string, bool) {
	enc := wire_encoder_init(allocator)
	defer wire_encoder_destroy(&enc)
	if err := wire_write_subtree_node(&enc, root, allocator); err != .None {
		return "", false
	}
	out_vml: C_Owned_Bytes
	st := crane_vml_serialize(c_bytes_from_slice(enc.buf[:]), &out_vml)
	defer crane_bytes_free(out_vml)
	if st != .OK { return "", false }
	return strings.clone(string(c_owned_to_slice(out_vml)), allocator), true
}

accept_parse :: proc(header: string, dialect_filter: string, allocator := context.allocator) -> (Client_Profile, f64, bool) {
	out_wire: C_Owned_Bytes
	quality: f64
	st := crane_accept_parse_detailed(c_bytes_from_string(header), c_bytes_from_string(dialect_filter), &out_wire, &quality)
	defer crane_bytes_free(out_wire)
	if st != .OK { return {}, 0, false }
	dec := wire_decoder_init(c_owned_to_slice(out_wire))
	prof, werr := wire_read_client_profile(&dec, allocator)
	if werr != .None { return {}, 0, false }
	return prof, quality, true
}

accept_format :: proc(profile: Client_Profile, allocator := context.allocator) -> (string, bool) {
	enc := wire_encoder_init(allocator)
	defer wire_encoder_destroy(&enc)
	wire_write_client_profile(&enc, profile)
	out_hdr: C_Owned_Bytes
	st := crane_accept_format(c_bytes_from_slice(enc.buf[:]), &out_hdr)
	defer crane_bytes_free(out_hdr)
	if st != .OK { return "", false }
	return strings.clone(string(c_owned_to_slice(out_hdr)), allocator), true
}

wire_to_json :: proc(kind: C_Wire_Kind, wire_bytes: []u8, allocator := context.allocator) -> (string, bool) {
	out_json: C_Owned_Bytes
	st := crane_wire_to_json(u32(kind), c_bytes_from_slice(wire_bytes), &out_json)
	defer crane_bytes_free(out_json)
	if st != .OK { return "", false }
	return strings.clone(string(c_owned_to_slice(out_json)), allocator), true
}

// ============================================================================
// Thread-Safe Mock_Host Wrapper with RW_Mutex Lifetime Guard (`SPEC.md` §4.3)
// ============================================================================

Host_Event_Callback :: #type proc(user: rawptr, kind: C_Event_Kind, tab_id: Tab_ID, payload: []u8)
Dynamic_Route_Callback :: #type proc(user: rawptr, url: string, accept_header: string, profile: Client_Profile, allocator: runtime.Allocator) -> string
Capability_Callback :: #type proc(user: rawptr, capability_id: string, method: string, payload_json: string, allocator: runtime.Allocator) -> string
Native_Function_Callback :: #type proc(user: rawptr, tab_id: Tab_ID, node_id: Node_ID, function_name: string, argument_json: string, allocator: runtime.Allocator) -> string
Supports_Probe_Callback :: #type proc(user: rawptr, statement: string) -> bool
Input_Hook_Callback :: #type proc(user: rawptr, tab_id: Tab_ID, ev: Input_Event)

@(private = "file")
Event_Box :: struct {
	allocator: runtime.Allocator,
	cb:        Host_Event_Callback,
	user:      rawptr,
}

@(private = "file")
Dynamic_Route_Box :: struct {
	allocator: runtime.Allocator,
	cb:        Dynamic_Route_Callback,
	user:      rawptr,
}

@(private = "file")
Capability_Box :: struct {
	allocator: runtime.Allocator,
	cb:        Capability_Callback,
	user:      rawptr,
}

@(private = "file")
Native_Fn_Box :: struct {
	allocator: runtime.Allocator,
	cb:        Native_Function_Callback,
	user:      rawptr,
}

@(private = "file")
Probe_Box :: struct {
	allocator: runtime.Allocator,
	cb:        Supports_Probe_Callback,
	user:      rawptr,
}

@(private = "file")
Input_Hook_Box :: struct {
	allocator: runtime.Allocator,
	cb:        Input_Hook_Callback,
	user:      rawptr,
}

@(private = "file")
c_event_trampoline :: proc "c" (ctx: rawptr, kind: u32, tab_id: u64, payload: C_Bytes) {
	if ctx == nil { return }
	box := (^Event_Box)(ctx)
	context = runtime.default_context()
	context.allocator = box.allocator
	if box.cb != nil {
		box.cb(box.user, C_Event_Kind(kind), tab_id, c_bytes_to_slice(payload))
	}
}

@(private = "file")
c_dynamic_route_trampoline :: proc "c" (ctx: rawptr, url: C_Bytes, accept_header: C_Bytes, profile_wire: C_Bytes) -> C_Owned_Bytes {
	if ctx == nil { return {} }
	box := (^Dynamic_Route_Box)(ctx)
	context = runtime.default_context()
	context.allocator = box.allocator
	if box.cb == nil { return {} }

	prof: Client_Profile
	prof_slice := c_bytes_to_slice(profile_wire)
	if len(prof_slice) > 0 {
		dec := wire_decoder_init(prof_slice)
		if decoded, err := wire_read_client_profile(&dec, box.allocator); err == .None {
			prof = decoded
		}
	}
	defer client_profile_destroy(&prof, box.allocator)

	vml := box.cb(box.user, string(c_bytes_to_slice(url)), string(c_bytes_to_slice(accept_header)), prof, box.allocator)
	defer delete(vml, box.allocator)
	return c_alloc_copy_string(vml)
}

@(private = "file")
c_dynamic_route_destroy :: proc "c" (ctx: rawptr) {
	if ctx == nil { return }
	box := (^Dynamic_Route_Box)(ctx)
	context = runtime.default_context()
	free(box, box.allocator)
}

@(private = "file")
c_capability_trampoline :: proc "c" (ctx: rawptr, capability_id: C_Bytes, method: C_Bytes, payload_json: C_Bytes) -> C_Owned_Bytes {
	if ctx == nil { return {} }
	box := (^Capability_Box)(ctx)
	context = runtime.default_context()
	context.allocator = box.allocator
	if box.cb == nil { return {} }
	res := box.cb(box.user, string(c_bytes_to_slice(capability_id)), string(c_bytes_to_slice(method)), string(c_bytes_to_slice(payload_json)), box.allocator)
	defer delete(res, box.allocator)
	return c_alloc_copy_string(res)
}

@(private = "file")
c_capability_destroy :: proc "c" (ctx: rawptr) {
	if ctx == nil { return }
	box := (^Capability_Box)(ctx)
	context = runtime.default_context()
	free(box, box.allocator)
}

@(private = "file")
c_native_fn_trampoline :: proc "c" (ctx: rawptr, tab_id: u64, node_id: u64, fn_name: C_Bytes, arg_json: C_Bytes) -> C_Owned_Bytes {
	if ctx == nil { return {} }
	box := (^Native_Fn_Box)(ctx)
	context = runtime.default_context()
	context.allocator = box.allocator
	if box.cb == nil { return {} }
	res := box.cb(box.user, tab_id, node_id, string(c_bytes_to_slice(fn_name)), string(c_bytes_to_slice(arg_json)), box.allocator)
	defer delete(res, box.allocator)
	return c_alloc_copy_string(res)
}

@(private = "file")
c_native_fn_destroy :: proc "c" (ctx: rawptr) {
	if ctx == nil { return }
	box := (^Native_Fn_Box)(ctx)
	context = runtime.default_context()
	free(box, box.allocator)
}

@(private = "file")
c_probe_trampoline :: proc "c" (ctx: rawptr, stmt: C_Bytes) -> bool {
	if ctx == nil { return false }
	box := (^Probe_Box)(ctx)
	context = runtime.default_context()
	context.allocator = box.allocator
	if box.cb == nil { return false }
	return box.cb(box.user, string(c_bytes_to_slice(stmt)))
}

@(private = "file")
c_probe_destroy :: proc "c" (ctx: rawptr) {
	if ctx == nil { return }
	box := (^Probe_Box)(ctx)
	context = runtime.default_context()
	free(box, box.allocator)
}

@(private = "file")
c_input_hook_trampoline :: proc "c" (ctx: rawptr, tab_id: u64, input_wire: C_Bytes) {
	if ctx == nil { return }
	box := (^Input_Hook_Box)(ctx)
	context = runtime.default_context()
	context.allocator = box.allocator
	if box.cb == nil { return }
	dec := wire_decoder_init(c_bytes_to_slice(input_wire))
	ev, err := wire_read_input_event(&dec, false, box.allocator)
	if err != .None { return }
	defer input_event_destroy(&ev, box.allocator)
	box.cb(box.user, tab_id, ev)
}

@(private = "file")
c_input_hook_destroy :: proc "c" (ctx: rawptr) {
	if ctx == nil { return }
	box := (^Input_Hook_Box)(ctx)
	context = runtime.default_context()
	free(box, box.allocator)
}

Mock_Host :: struct {
	allocator: runtime.Allocator,
	lock:      sync.RW_Mutex,
	handle:    Crane_Mock_Host_Ptr,
	event_box: ^Event_Box,
}

mock_host_init :: proc(h: ^Mock_Host, mode: C_Host_Mode, dialect: string, allocator := context.allocator) -> bool {
	h^ = Mock_Host{allocator = allocator}
	opts := C_Mock_Host_Options{
		struct_size = u32(size_of(C_Mock_Host_Options)),
		mode        = u32(mode),
		dialect     = c_bytes_from_string(dialect),
	}
	h.handle = crane_mock_host_create(&opts)
	return h.handle != nil
}

// Explicitly clears all installed callbacks before destroying handle (`SPEC.md` §4.3).
mock_host_destroy :: proc(h: ^Mock_Host) {
	sync.rw_mutex_lock(&h.lock)
	defer sync.rw_mutex_unlock(&h.lock)
	if h.handle != nil {
		crane_mock_host_set_delegate(h.handle, nil, nil)
		crane_mock_host_set_input_hook(h.handle, nil, nil, nil)
		crane_mock_host_set_dialog_hook(h.handle, nil, nil, nil)
		crane_mock_host_set_profile_hook(h.handle, nil, nil, nil)
		crane_mock_host_set_capability_hook(h.handle, nil, nil, nil)
		crane_mock_host_set_native_function_hook(h.handle, nil, nil, nil)
		crane_mock_host_shutdown(h.handle)
		crane_mock_host_destroy(h.handle)
		h.handle = nil
	}
	if h.event_box != nil {
		free(h.event_box, h.allocator)
		h.event_box = nil
	}
}

mock_host_set_delegate :: proc(h: ^Mock_Host, cb: Host_Event_Callback, user: rawptr) {
	sync.rw_mutex_lock(&h.lock)
	defer sync.rw_mutex_unlock(&h.lock)
	if h.handle == nil { return }
	if h.event_box != nil {
		crane_mock_host_set_delegate(h.handle, nil, nil)
		free(h.event_box, h.allocator)
		h.event_box = nil
	}
	if cb != nil {
		box := new(Event_Box, h.allocator)
		box^ = Event_Box{allocator = h.allocator, cb = cb, user = user}
		h.event_box = box
		crane_mock_host_set_delegate(h.handle, c_event_trampoline, box)
	}
}

mock_host_start :: proc(h: ^Mock_Host) -> C_Status {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return .Shutdown }
	return crane_mock_host_start(h.handle)
}

mock_host_shutdown :: proc(h: ^Mock_Host) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	crane_mock_host_set_delegate(h.handle, nil, nil)
	crane_mock_host_set_capability_hook(h.handle, nil, nil, nil)
	crane_mock_host_set_native_function_hook(h.handle, nil, nil, nil)
	crane_mock_host_shutdown(h.handle)
}

mock_host_register_dialect_manifest :: proc(h: ^Mock_Host, manifest: Dialect_Manifest) -> C_Status {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return .Shutdown }
	enc := wire_encoder_init(h.allocator)
	defer wire_encoder_destroy(&enc)
	wire_write_dialect_manifest(&enc, manifest)
	return crane_mock_host_register_dialect_manifest(h.handle, c_bytes_from_slice(enc.buf[:]))
}

mock_host_set_dialect_capabilities :: proc(h: ^Mock_Host, caps: Dialect_Capabilities, probe: Supports_Probe_Callback = nil, user: rawptr = nil) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	enc := wire_encoder_init(h.allocator)
	defer wire_encoder_destroy(&enc)
	wire_write_dialect_capabilities(&enc, caps)
	if probe != nil {
		box := new(Probe_Box, h.allocator)
		box^ = Probe_Box{allocator = h.allocator, cb = probe, user = user}
		crane_mock_host_set_dialect_capabilities(h.handle, c_bytes_from_slice(enc.buf[:]), c_probe_trampoline, box, c_probe_destroy)
	} else {
		crane_mock_host_set_dialect_capabilities(h.handle, c_bytes_from_slice(enc.buf[:]), nil, nil, nil)
	}
}

mock_host_set_client_profile :: proc(h: ^Mock_Host, profile: Client_Profile) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	enc := wire_encoder_init(h.allocator)
	defer wire_encoder_destroy(&enc)
	wire_write_client_profile(&enc, profile)
	crane_mock_host_set_client_profile(h.handle, c_bytes_from_slice(enc.buf[:]))
}

mock_host_register_route :: proc(h: ^Mock_Host, path_or_url: string, vml: string, offline_cached := false) -> C_Status {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return .Shutdown }
	return crane_mock_host_register_route(h.handle, c_bytes_from_string(path_or_url), c_bytes_from_string(vml), offline_cached)
}

mock_host_register_dynamic_route :: proc(h: ^Mock_Host, path_or_url: string, cb: Dynamic_Route_Callback, user: rawptr, offline_cached := false) -> C_Status {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return .Shutdown }
	box := new(Dynamic_Route_Box, h.allocator)
	box^ = Dynamic_Route_Box{allocator = h.allocator, cb = cb, user = user}
	return crane_mock_host_register_dynamic_route(h.handle, c_bytes_from_string(path_or_url), c_dynamic_route_trampoline, box, c_dynamic_route_destroy, offline_cached)
}

mock_host_register_failing_route :: proc(h: ^Mock_Host, path_or_url: string, status_code: Maybe(i32), message: string, is_offline := false) -> C_Status {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return .Shutdown }
	code, has_code := status_code.?
	return crane_mock_host_register_failing_route(h.handle, c_bytes_from_string(path_or_url), has_code, code, c_bytes_from_string(message), is_offline)
}

mock_host_register_stylesheet :: proc(h: ^Mock_Host, path_or_url: string, content_type: string, body: string, offline_cached := true) -> C_Status {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return .Shutdown }
	return crane_mock_host_register_stylesheet(h.handle, c_bytes_from_string(path_or_url), c_bytes_from_string(content_type), c_bytes_from_string(body), offline_cached)
}

mock_host_set_input_hook :: proc(h: ^Mock_Host, cb: Input_Hook_Callback, user: rawptr) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	if cb == nil {
		crane_mock_host_set_input_hook(h.handle, nil, nil, nil)
		return
	}
	box := new(Input_Hook_Box, h.allocator)
	box^ = Input_Hook_Box{allocator = h.allocator, cb = cb, user = user}
	crane_mock_host_set_input_hook(h.handle, c_input_hook_trampoline, box, c_input_hook_destroy)
}

mock_host_set_capability_hook :: proc(h: ^Mock_Host, cb: Capability_Callback, user: rawptr) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	if cb == nil {
		crane_mock_host_set_capability_hook(h.handle, nil, nil, nil)
		return
	}
	box := new(Capability_Box, h.allocator)
	box^ = Capability_Box{allocator = h.allocator, cb = cb, user = user}
	crane_mock_host_set_capability_hook(h.handle, c_capability_trampoline, box, c_capability_destroy)
}

mock_host_invoke_capability :: proc(h: ^Mock_Host, capability_id: string, method: string, payload_json: string, allocator := context.allocator) -> (string, C_Status) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return "", .Shutdown }
	out: C_Owned_Bytes
	st := crane_mock_host_invoke_capability(h.handle, c_bytes_from_string(capability_id), c_bytes_from_string(method), c_bytes_from_string(payload_json), &out)
	defer crane_bytes_free(out)
	if st != .OK { return "", st }
	return strings.clone(string(c_owned_to_slice(out)), allocator), .OK
}

mock_host_set_native_function_hook :: proc(h: ^Mock_Host, cb: Native_Function_Callback, user: rawptr) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	if cb == nil {
		crane_mock_host_set_native_function_hook(h.handle, nil, nil, nil)
		return
	}
	box := new(Native_Fn_Box, h.allocator)
	box^ = Native_Fn_Box{allocator = h.allocator, cb = cb, user = user}
	crane_mock_host_set_native_function_hook(h.handle, c_native_fn_trampoline, box, c_native_fn_destroy)
}

mock_host_invoke_native_function :: proc(h: ^Mock_Host, tab_id: Tab_ID, node_id: Node_ID, fn_name: string, arg_json: string, allocator := context.allocator) -> (string, C_Status) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return "", .Shutdown }
	out: C_Owned_Bytes
	st := crane_mock_host_invoke_native_function(h.handle, tab_id, node_id, c_bytes_from_string(fn_name), c_bytes_from_string(arg_json), &out)
	defer crane_bytes_free(out)
	if st != .OK { return "", st }
	return strings.clone(string(c_owned_to_slice(out)), allocator), .OK
}

mock_host_register_capability_id :: proc(h: ^Mock_Host, capability_id: string) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	crane_mock_host_register_capability_id(h.handle, c_bytes_from_string(capability_id))
}

mock_host_unregister_capability_id :: proc(h: ^Mock_Host, capability_id: string) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	crane_mock_host_unregister_capability_id(h.handle, c_bytes_from_string(capability_id))
}

mock_host_create_tab :: proc(h: ^Mock_Host, initial_url := "") -> (Tab_ID, C_Status) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return 0, .Shutdown }
	tid: u64
	st := crane_mock_host_create_tab(h.handle, c_bytes_from_string(initial_url), &tid)
	return tid, st
}

mock_host_close_tab :: proc(h: ^Mock_Host, tab_id: Tab_ID) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	crane_mock_host_close_tab(h.handle, tab_id)
}

mock_host_navigate :: proc(h: ^Mock_Host, tab_id: Tab_ID, url: string) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	crane_mock_host_navigate(h.handle, tab_id, c_bytes_from_string(url))
}

mock_host_reload :: proc(h: ^Mock_Host, tab_id: Tab_ID) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	crane_mock_host_reload(h.handle, tab_id)
}

mock_host_go_history :: proc(h: ^Mock_Host, tab_id: Tab_ID, delta: i64) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	clamped := clamp(delta, i64(-1024), i64(1024))
	crane_mock_host_go_history(h.handle, tab_id, clamped)
}

mock_host_request_resync :: proc(h: ^Mock_Host, tab_id: Tab_ID) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	crane_mock_host_request_resync(h.handle, tab_id)
}

mock_host_dispatch_input :: proc(h: ^Mock_Host, tab_id: Tab_ID, ev: Input_Event) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	enc := wire_encoder_init(h.allocator)
	defer wire_encoder_destroy(&enc)
	wire_write_input_event(&enc, ev)
	crane_mock_host_dispatch_input(h.handle, tab_id, c_bytes_from_slice(enc.buf[:]))
}

mock_host_respond_dialog :: proc(h: ^Mock_Host, request_id: u64, resp: Dialog_Response) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	enc := wire_encoder_init(h.allocator)
	defer wire_encoder_destroy(&enc)
	wire_write_dialog_response(&enc, resp)
	crane_mock_host_respond_dialog(h.handle, request_id, c_bytes_from_slice(enc.buf[:]))
}

mock_host_load_vml :: proc(h: ^Mock_Host, tab_id: Tab_ID, url: string, vml: string, hint := Presentation_Hint.None) -> C_Status {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return .Shutdown }
	return crane_mock_host_load_vml_ex(h.handle, tab_id, c_bytes_from_string(url), c_bytes_from_string(vml), u8(hint), nil)
}

mock_host_allocate_node_ids :: proc(h: ^Mock_Host, tab_id: Tab_ID, count: u64) -> (Node_ID, C_Status) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return 0, .Shutdown }
	base: u64
	st := crane_mock_host_allocate_node_ids(h.handle, tab_id, count, &base)
	return base, st
}

mock_host_emit_ops :: proc(h: ^Mock_Host, tab_id: Tab_ID, ops: []Render_Op, explicit_seq: Maybe(u64) = nil) -> C_Status {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return .Shutdown }
	enc := wire_encoder_init(h.allocator)
	defer wire_encoder_destroy(&enc)
	if err := wire_write_render_ops(&enc, ops, h.allocator); err != .None {
		return .Invalid_Argument
	}
	seq, has_seq := explicit_seq.?
	return crane_mock_host_emit_ops(h.handle, tab_id, c_bytes_from_slice(enc.buf[:]), has_seq, seq, nil)
}

mock_host_emit_dialog :: proc(h: ^Mock_Host, req: Dialog_Request) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	enc := wire_encoder_init(h.allocator)
	defer wire_encoder_destroy(&enc)
	wire_write_dialog_request(&enc, req)
	crane_mock_host_emit_dialog(h.handle, c_bytes_from_slice(enc.buf[:]))
}

mock_host_emit_console :: proc(h: ^Mock_Host, level: Console_Level, msg: string) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	crane_mock_host_emit_console(h.handle, u8(level), c_bytes_from_string(msg))
}

mock_host_emit_font_face :: proc(h: ^Mock_Host, ff: Font_Face_Payload) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	enc := wire_encoder_init(h.allocator)
	defer wire_encoder_destroy(&enc)
	wire_write_font_face_payload(&enc, ff)
	crane_mock_host_emit_font_face(h.handle, c_bytes_from_slice(enc.buf[:]))
}

mock_host_simulate_connection_state :: proc(h: ^Mock_Host, tab_id: Tab_ID, cs: Connection_State) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	enc := wire_encoder_init(h.allocator)
	defer wire_encoder_destroy(&enc)
	wire_write_connection_state(&enc, cs)
	crane_mock_host_simulate_connection_state(h.handle, tab_id, c_bytes_from_slice(enc.buf[:]))
}

mock_host_set_simulated_offline :: proc(h: ^Mock_Host, offline: bool) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	crane_mock_host_set_simulated_offline(h.handle, offline)
}

mock_host_is_simulated_offline :: proc(h: ^Mock_Host) -> bool {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return false }
	return crane_mock_host_is_simulated_offline(h.handle)
}

mock_host_set_viewport :: proc(h: ^Mock_Host, tab_id: Tab_ID, metrics: C_Viewport_Metrics) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	crane_mock_host_set_viewport(h.handle, tab_id, metrics)
}

mock_host_set_css_env :: proc(h: ^Mock_Host, tab_id: Tab_ID, env: CSS_Env) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	enc := wire_encoder_init(h.allocator)
	defer wire_encoder_destroy(&enc)
	wire_write_css_env(&enc, env)
	crane_mock_host_set_css_env(h.handle, tab_id, c_bytes_from_slice(enc.buf[:]))
}

mock_host_set_preferences :: proc(h: ^Mock_Host, prefs: User_Preferences) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	enc := wire_encoder_init(h.allocator)
	defer wire_encoder_destroy(&enc)
	wire_write_user_preferences(&enc, prefs)
	crane_mock_host_set_preferences(h.handle, c_bytes_from_slice(enc.buf[:]))
}

mock_host_set_network_reachability :: proc(h: ^Mock_Host, r: Reachability_State) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	enc := wire_encoder_init(h.allocator)
	defer wire_encoder_destroy(&enc)
	wire_write_reachability(&enc, r)
	crane_mock_host_set_network_reachability(h.handle, c_bytes_from_slice(enc.buf[:]))
}

mock_host_notify_layout_updated :: proc(h: ^Mock_Host, tab_id: Tab_ID) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	crane_mock_host_notify_layout_updated(h.handle, tab_id)
}

mock_host_notify_memory_pressure :: proc(h: ^Mock_Host, level: u8) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	crane_mock_host_notify_memory_pressure(h.handle, level)
}

mock_host_flush_storage :: proc(h: ^Mock_Host) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	crane_mock_host_flush_storage(h.handle)
}

mock_host_query_dialect_manifest :: proc(h: ^Mock_Host, allocator := context.allocator) -> (Dialect_Manifest, C_Status) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return {}, .Shutdown }
	out: C_Owned_Bytes
	st := crane_mock_host_query(h.handle, u32(C_Query_Kind.Dialect_Manifest), 0, &out)
	defer crane_bytes_free(out)
	if st != .OK { return {}, st }
	dec := wire_decoder_init(c_owned_to_slice(out))
	m, err := wire_read_dialect_manifest(&dec, allocator)
	if err != .None { return {}, .Parse_Failed }
	return m, .OK
}

mock_host_query_last_accept_header :: proc(h: ^Mock_Host, tab_id: Tab_ID, allocator := context.allocator) -> (string, C_Status) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return "", .Shutdown }
	out: C_Owned_Bytes
	st := crane_mock_host_query(h.handle, u32(C_Query_Kind.Last_Accept_Header), tab_id, &out)
	defer crane_bytes_free(out)
	if st != .OK { return "", st }
	return strings.clone(string(c_owned_to_slice(out)), allocator), .OK
}

mock_host_query_summary :: proc(h: ^Mock_Host) -> (Host_Summary, C_Status) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return {}, .Shutdown }
	out: C_Owned_Bytes
	st := crane_mock_host_query(h.handle, u32(C_Query_Kind.Summary), 0, &out)
	defer crane_bytes_free(out)
	if st != .OK { return {}, st }
	dec := wire_decoder_init(c_owned_to_slice(out))
	s, err := wire_read_host_summary(&dec)
	if err != .None { return {}, .Parse_Failed }
	return s, .OK
}

mock_host_query_capability_ids :: proc(h: ^Mock_Host, allocator := context.allocator) -> ([]string, C_Status) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return nil, .Shutdown }
	out: C_Owned_Bytes
	st := crane_mock_host_query(h.handle, u32(C_Query_Kind.Capability_IDs), 0, &out)
	defer crane_bytes_free(out)
	if st != .OK { return nil, st }
	dec := wire_decoder_init(c_owned_to_slice(out))
	list, err := wire_read_str_list_owned(&dec, allocator)
	if err != .None { return nil, .Parse_Failed }
	return list, .OK
}

mock_host_start_devtools :: proc(h: ^Mock_Host, opts: DevTools_Options, allocator := context.allocator) -> (DevTools_Info, C_Status) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return {}, .Shutdown }
	enc := wire_encoder_init(h.allocator)
	defer wire_encoder_destroy(&enc)
	wire_write_devtools_options(&enc, opts)
	out: C_Owned_Bytes
	st := crane_mock_host_start_devtools(h.handle, c_bytes_from_slice(enc.buf[:]), &out)
	defer crane_bytes_free(out)
	if st != .OK { return {}, st }
	dec := wire_decoder_init(c_owned_to_slice(out))
	info, err := wire_read_devtools_info(&dec, allocator)
	if err != .None { return {}, .Parse_Failed }
	return info, .OK
}

mock_host_stop_devtools :: proc(h: ^Mock_Host) {
	sync.rw_mutex_shared_lock(&h.lock)
	defer sync.rw_mutex_shared_unlock(&h.lock)
	if h.handle == nil { return }
	crane_mock_host_stop_devtools(h.handle)
}
