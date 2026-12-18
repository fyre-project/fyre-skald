package fyre_bridge

import "core:c"
import "core:mem"

when ODIN_OS == .Darwin && ODIN_ARCH == .arm64 {
	foreign import crane_mock "../../third_party/crane-mock/native/macos-arm64/libcrane_mock_odin.a"
} else when ODIN_OS == .Darwin && ODIN_ARCH == .amd64 {
	foreign import crane_mock "../../third_party/crane-mock/native/macos-x86_64/libcrane_mock_odin.a"
} else when ODIN_OS == .Linux && ODIN_ARCH == .amd64 {
	foreign import crane_mock "../../third_party/crane-mock/native/linux-x86_64/libcrane_mock.a"
} else when ODIN_OS == .Linux && ODIN_ARCH == .arm64 {
	foreign import crane_mock "../../third_party/crane-mock/native/linux-aarch64/libcrane_mock.a"
} else when ODIN_OS == .Windows && ODIN_ARCH == .amd64 {
	foreign import crane_mock "../../third_party/crane-mock/native/windows-x86_64/libcrane_mock.a"
} else when ODIN_OS == .Windows && ODIN_ARCH == .arm64 {
	foreign import crane_mock "../../third_party/crane-mock/native/windows-aarch64/libcrane_mock.a"
}

CRANE_MOCK_ABI_VERSION  :: u32(1)
CRANE_MOCK_WIRE_VERSION :: u32(1)
CRANE_MOCK_WIRE_MAGIC   :: u32(0x46595201) // LE bytes: 01 52 59 46

Crane_Mock_Host_Ptr :: distinct rawptr
Crane_Geometry_Ptr  :: distinct rawptr

C_Status :: enum c.int {
	OK                = 0,
	Invalid_Argument  = 1,
	No_Such_Tab       = 2,
	Out_Of_Memory     = 3,
	Parse_Failed      = 4,
	Navigation_Failed = 5,
	Shutdown          = 6,
	Internal          = 7,
}

C_Host_Mode :: enum u32 {
	Local_VML    = 0,
	Programmatic = 1,
}

C_Wire_Kind :: enum u32 {
	Subtree_Node     = 1,
	Render_Commit    = 2,
	Input_Event      = 3,
	Navigation_Event = 4,
	Client_Profile   = 5,
	Dialect_Manifest = 6,
}

C_Event_Kind :: enum u32 {
	Render_Commit      = 1,
	Navigation         = 2,
	Dialog_Request     = 3,
	Console            = 4,
	Navigation_Failure = 5,
	Connection_State   = 6,
	Font_Face          = 7,
}

C_Query_Kind :: enum u32 {
	Summary               = 1,
	Open_Tabs             = 2,
	Tab_Tree              = 3,
	Tab_History           = 4,
	Last_Accept_Header    = 5,
	Recorded_Inputs       = 6,
	Recorded_Navs         = 7,
	Recorded_Dialogs      = 8,
	Recorded_Profiles     = 9,
	Recorded_Reachability = 10,
	Recorded_Prefs        = 11,
	Recorded_Memory       = 12,
	Capability_IDs        = 13,
	Dialect_Manifest      = 14,
	DevTools_Info         = 15,
}

C_Bytes :: struct {
	ptr: [^]u8,
	len: c.size_t,
}

C_Owned_Bytes :: struct {
	ptr: [^]u8,
	len: c.size_t,
}

C_Rect :: struct {
	x:      f64,
	y:      f64,
	width:  f64,
	height: f64,
}

C_Scroll_Metrics :: struct {
	offset_x:        f64,
	offset_y:        f64,
	content_width:   f64,
	content_height:  f64,
	viewport_width:  f64,
	viewport_height: f64,
}

C_Viewport_Metrics :: struct {
	width:           f64,
	height:          f64,
	scale_factor:    f64,
	refresh_rate_hz: f64,
}

C_Supports_Probe_Fn    :: #type proc "c" (ctx: rawptr, modifier_statement: C_Bytes) -> bool
C_Event_Fn             :: #type proc "c" (ctx: rawptr, kind: u32, tab_id: u64, payload: C_Bytes)
C_Dynamic_Route_Fn     :: #type proc "c" (ctx: rawptr, url: C_Bytes, accept_header: C_Bytes, parsed_profile_wire: C_Bytes) -> C_Owned_Bytes
C_Destroy_Ctx_Fn       :: #type proc "c" (ctx: rawptr)
C_Input_Hook_Fn        :: #type proc "c" (ctx: rawptr, tab_id: u64, input_event_wire: C_Bytes)
C_Dialog_Hook_Fn       :: #type proc "c" (ctx: rawptr, request_id: u64, dialog_response_wire: C_Bytes)
C_Profile_Hook_Fn      :: #type proc "c" (ctx: rawptr, profile_wire: C_Bytes)
C_Capability_Invoke_Fn :: #type proc "c" (ctx: rawptr, capability_id: C_Bytes, method: C_Bytes, payload_json: C_Bytes) -> C_Owned_Bytes
C_Native_Function_Fn   :: #type proc "c" (ctx: rawptr, tab_id: u64, node_id: u64, function_name: C_Bytes, argument_json: C_Bytes) -> C_Owned_Bytes

C_Mock_Host_Options :: struct {
	struct_size: u32,
	mode:        u32,
	dialect:     C_Bytes,
	on_event:    C_Event_Fn,
	event_ctx:   rawptr,
}

@(default_calling_convention = "c")
foreign crane_mock {
	crane_bytes_free :: proc(bytes: C_Owned_Bytes) ---
	crane_alloc_bytes :: proc(len: c.size_t) -> C_Owned_Bytes ---
	crane_mock_version :: proc() -> cstring ---

	// Stateless VML, VSS, Accept & Wire helpers
	crane_vml_parse :: proc(vml: C_Bytes, io_next_node_id: ^u64, extract_envelope: bool, out_wire: ^C_Owned_Bytes, out_err: ^C_Owned_Bytes) -> C_Status ---
	crane_vml_parse_ex :: proc(vml: C_Bytes, io_next_node_id: ^u64, extract_envelope: bool, out_wire: ^C_Owned_Bytes, out_err: ^C_Owned_Bytes, out_err_line: ^u32, out_err_col: ^u32) -> C_Status ---
	crane_vml_serialize :: proc(node_wire: C_Bytes, out_vml: ^C_Owned_Bytes) -> C_Status ---
	crane_vss_strip_comments :: proc(css: C_Bytes, out_clean: ^C_Owned_Bytes) -> C_Status ---
	crane_vss_resolve_url :: proc(raw_url: C_Bytes, base_url: C_Bytes, out_resolved: ^C_Owned_Bytes) -> C_Status ---
	crane_vss_resolve_url_ex :: proc(raw_url: C_Bytes, base_url: C_Bytes, allow_data_scheme: bool, out_resolved: ^C_Owned_Bytes) -> C_Status ---
	crane_vss_parse :: proc(css: C_Bytes, base_url: C_Bytes, out_wire: ^C_Owned_Bytes) -> C_Status ---
	crane_vss_parse_inline_style :: proc(style_text: C_Bytes, out_wire: ^C_Owned_Bytes) -> C_Status ---
	crane_vss_resolve :: proc(request_wire: C_Bytes, probe_fn: C_Supports_Probe_Fn, probe_ctx: rawptr, out_wire: ^C_Owned_Bytes) -> C_Status ---
	crane_accept_parse :: proc(header: C_Bytes, dialect_filter: C_Bytes, out_profile_wire: ^C_Owned_Bytes) -> C_Status ---
	crane_accept_parse_detailed :: proc(header: C_Bytes, dialect_filter: C_Bytes, out_profile_wire: ^C_Owned_Bytes, out_quality: ^f64) -> C_Status ---
	crane_accept_format :: proc(profile_wire: C_Bytes, out_header: ^C_Owned_Bytes) -> C_Status ---
	crane_wire_to_json :: proc(kind: u32, wire: C_Bytes, out_json: ^C_Owned_Bytes) -> C_Status ---

	// GeometrySnapshot
	crane_geometry_create :: proc() -> Crane_Geometry_Ptr ---
	crane_geometry_destroy :: proc(g: Crane_Geometry_Ptr) ---
	crane_geometry_reset :: proc(g: Crane_Geometry_Ptr) ---
	crane_geometry_update_node :: proc(g: Crane_Geometry_Ptr, node_id: u64, frame: C_Rect, is_rendered: bool, z_order: i64, has_scroll: bool, scroll: C_Scroll_Metrics, has_rendered_text: bool, rendered_text: C_Bytes) ---
	crane_geometry_update_scroll :: proc(g: Crane_Geometry_Ptr, node_id: u64, metrics: C_Scroll_Metrics) ---
	crane_geometry_remove_node :: proc(g: Crane_Geometry_Ptr, node_id: u64) ---
	crane_geometry_update_viewport :: proc(g: Crane_Geometry_Ptr, viewport: C_Viewport_Metrics) ---
	crane_geometry_get_viewport :: proc(g: Crane_Geometry_Ptr) -> C_Viewport_Metrics ---
	crane_geometry_hit_test :: proc(g: Crane_Geometry_Ptr, x: f64, y: f64, out_node_id: ^u64) -> bool ---
	crane_geometry_get_layout_box :: proc(g: Crane_Geometry_Ptr, node_id: u64, out_rect: ^C_Rect) -> bool ---
	crane_geometry_is_rendered :: proc(g: Crane_Geometry_Ptr, node_id: u64) -> bool ---
	crane_geometry_get_scroll :: proc(g: Crane_Geometry_Ptr, node_id: u64, out_scroll: ^C_Scroll_Metrics) -> bool ---
	crane_geometry_get_rendered_text :: proc(g: Crane_Geometry_Ptr, node_id: u64, out_text: ^C_Owned_Bytes) -> bool ---
	crane_geometry_tracked_count :: proc(g: Crane_Geometry_Ptr) -> c.size_t ---

	// Stateful MockHost
	crane_mock_host_create :: proc(options: ^C_Mock_Host_Options) -> Crane_Mock_Host_Ptr ---
	crane_mock_host_destroy :: proc(host: Crane_Mock_Host_Ptr) ---
	crane_mock_host_set_delegate :: proc(host: Crane_Mock_Host_Ptr, on_event: C_Event_Fn, event_ctx: rawptr) ---
	crane_mock_host_start :: proc(host: Crane_Mock_Host_Ptr) -> C_Status ---
	crane_mock_host_shutdown :: proc(host: Crane_Mock_Host_Ptr) ---

	crane_mock_host_register_route :: proc(host: Crane_Mock_Host_Ptr, path_or_url: C_Bytes, vml: C_Bytes, offline_cached: bool) -> C_Status ---
	crane_mock_host_register_dynamic_route :: proc(host: Crane_Mock_Host_Ptr, path_or_url: C_Bytes, handler: C_Dynamic_Route_Fn, handler_ctx: rawptr, destroy_ctx: C_Destroy_Ctx_Fn, offline_cached: bool) -> C_Status ---
	crane_mock_host_register_failing_route :: proc(host: Crane_Mock_Host_Ptr, path_or_url: C_Bytes, has_status_code: bool, status_code: i32, message: C_Bytes, is_offline: bool) -> C_Status ---
	crane_mock_host_register_stylesheet :: proc(host: Crane_Mock_Host_Ptr, path_or_url: C_Bytes, content_type: C_Bytes, body: C_Bytes, offline_cached: bool) -> C_Status ---
	crane_mock_host_register_failing_stylesheet :: proc(host: Crane_Mock_Host_Ptr, path_or_url: C_Bytes, status_code: i32, message: C_Bytes) -> C_Status ---
	crane_mock_host_unregister_stylesheet :: proc(host: Crane_Mock_Host_Ptr, path_or_url: C_Bytes) ---

	crane_mock_host_set_input_hook :: proc(host: Crane_Mock_Host_Ptr, hook: C_Input_Hook_Fn, ctx: rawptr, destroy_ctx: C_Destroy_Ctx_Fn) ---
	crane_mock_host_set_dialog_hook :: proc(host: Crane_Mock_Host_Ptr, hook: C_Dialog_Hook_Fn, ctx: rawptr, destroy_ctx: C_Destroy_Ctx_Fn) ---
	crane_mock_host_set_profile_hook :: proc(host: Crane_Mock_Host_Ptr, hook: C_Profile_Hook_Fn, ctx: rawptr, destroy_ctx: C_Destroy_Ctx_Fn) ---
	crane_mock_host_set_capability_hook :: proc(host: Crane_Mock_Host_Ptr, hook: C_Capability_Invoke_Fn, ctx: rawptr, destroy_ctx: C_Destroy_Ctx_Fn) ---
	crane_mock_host_invoke_capability :: proc(host: Crane_Mock_Host_Ptr, capability_id: C_Bytes, method: C_Bytes, payload_json: C_Bytes, out_result_json: ^C_Owned_Bytes) -> C_Status ---
	crane_mock_host_set_native_function_hook :: proc(host: Crane_Mock_Host_Ptr, hook: C_Native_Function_Fn, ctx: rawptr, destroy_ctx: C_Destroy_Ctx_Fn) ---
	crane_mock_host_invoke_native_function :: proc(host: Crane_Mock_Host_Ptr, tab_id: u64, node_id: u64, function_name: C_Bytes, argument_json: C_Bytes, out_result_json: ^C_Owned_Bytes) -> C_Status ---

	crane_mock_host_create_tab :: proc(host: Crane_Mock_Host_Ptr, initial_url: C_Bytes, out_tab_id: ^u64) -> C_Status ---
	crane_mock_host_close_tab :: proc(host: Crane_Mock_Host_Ptr, tab_id: u64) ---
	crane_mock_host_navigate :: proc(host: Crane_Mock_Host_Ptr, tab_id: u64, url: C_Bytes) ---
	crane_mock_host_reload :: proc(host: Crane_Mock_Host_Ptr, tab_id: u64) ---
	crane_mock_host_go_history :: proc(host: Crane_Mock_Host_Ptr, tab_id: u64, delta: i64) ---
	crane_mock_host_request_resync :: proc(host: Crane_Mock_Host_Ptr, tab_id: u64) ---

	crane_mock_host_dispatch_input :: proc(host: Crane_Mock_Host_Ptr, tab_id: u64, input_wire: C_Bytes) ---
	crane_mock_host_respond_dialog :: proc(host: Crane_Mock_Host_Ptr, request_id: u64, response_wire: C_Bytes) ---
	crane_mock_host_load_vml :: proc(host: Crane_Mock_Host_Ptr, tab_id: u64, url: C_Bytes, vml: C_Bytes, out_commit_wire: ^C_Owned_Bytes) -> C_Status ---
	crane_mock_host_load_vml_ex :: proc(host: Crane_Mock_Host_Ptr, tab_id: u64, url: C_Bytes, vml: C_Bytes, presentation_hint: u8, out_commit_wire: ^C_Owned_Bytes) -> C_Status ---
	crane_mock_host_allocate_node_ids :: proc(host: Crane_Mock_Host_Ptr, tab_id: u64, count: u64, out_base_id: ^u64) -> C_Status ---
	crane_mock_host_emit_ops :: proc(host: Crane_Mock_Host_Ptr, tab_id: u64, ops_wire: C_Bytes, has_explicit_sequence: bool, explicit_sequence: u64, out_commit_wire: ^C_Owned_Bytes) -> C_Status ---
	crane_mock_host_emit_commit :: proc(host: Crane_Mock_Host_Ptr, commit_wire: C_Bytes) ---
	crane_mock_host_emit_navigation :: proc(host: Crane_Mock_Host_Ptr, nav_wire: C_Bytes) ---
	crane_mock_host_emit_navigation_failure :: proc(host: Crane_Mock_Host_Ptr, tab_id: u64, failure_wire: C_Bytes) ---
	crane_mock_host_emit_dialog :: proc(host: Crane_Mock_Host_Ptr, dialog_wire: C_Bytes) ---
	crane_mock_host_emit_console :: proc(host: Crane_Mock_Host_Ptr, level: u8, message: C_Bytes) ---
	crane_mock_host_emit_font_face :: proc(host: Crane_Mock_Host_Ptr, font_face_wire: C_Bytes) ---
	crane_mock_host_simulate_connection_state :: proc(host: Crane_Mock_Host_Ptr, tab_id: u64, state_wire: C_Bytes) ---

	crane_mock_host_set_client_profile :: proc(host: Crane_Mock_Host_Ptr, profile_wire: C_Bytes) ---
	crane_mock_host_set_dialect_capabilities :: proc(host: Crane_Mock_Host_Ptr, capabilities_wire: C_Bytes, probe_fn: C_Supports_Probe_Fn, probe_ctx: rawptr, destroy_ctx: C_Destroy_Ctx_Fn) ---
	crane_mock_host_register_dialect_manifest :: proc(host: Crane_Mock_Host_Ptr, manifest_wire: C_Bytes) -> C_Status ---
	crane_mock_host_start_devtools :: proc(host: Crane_Mock_Host_Ptr, options_wire: C_Bytes, out_info_wire: ^C_Owned_Bytes) -> C_Status ---
	crane_mock_host_stop_devtools :: proc(host: Crane_Mock_Host_Ptr) ---
	crane_mock_host_set_simulated_offline :: proc(host: Crane_Mock_Host_Ptr, offline: bool) ---
	crane_mock_host_is_simulated_offline :: proc(host: Crane_Mock_Host_Ptr) -> bool ---
	crane_mock_host_set_network_reachability :: proc(host: Crane_Mock_Host_Ptr, reachability_wire: C_Bytes) ---
	crane_mock_host_set_visibility :: proc(host: Crane_Mock_Host_Ptr, tab_id: u64, visible: bool) ---
	crane_mock_host_set_viewport :: proc(host: Crane_Mock_Host_Ptr, tab_id: u64, metrics: C_Viewport_Metrics) ---
	crane_mock_host_set_css_env :: proc(host: Crane_Mock_Host_Ptr, tab_id: u64, css_env_wire: C_Bytes) ---
	crane_mock_host_set_preferences :: proc(host: Crane_Mock_Host_Ptr, prefs_wire: C_Bytes) ---
	crane_mock_host_notify_layout_updated :: proc(host: Crane_Mock_Host_Ptr, tab_id: u64) ---
	crane_mock_host_notify_memory_pressure :: proc(host: Crane_Mock_Host_Ptr, level: u8) ---
	crane_mock_host_flush_storage :: proc(host: Crane_Mock_Host_Ptr) ---
	crane_mock_host_register_capability_id :: proc(host: Crane_Mock_Host_Ptr, capability_id: C_Bytes) ---
	crane_mock_host_unregister_capability_id :: proc(host: Crane_Mock_Host_Ptr, capability_id: C_Bytes) ---
	crane_mock_host_query :: proc(host: Crane_Mock_Host_Ptr, query_kind: u32, tab_id: u64, out_wire: ^C_Owned_Bytes) -> C_Status ---
}

c_bytes_from_slice :: proc(b: []u8) -> C_Bytes {
	if len(b) == 0 { return {} }
	return C_Bytes{ptr = raw_data(b), len = c.size_t(len(b))}
}

c_bytes_from_string :: proc(s: string) -> C_Bytes {
	if len(s) == 0 { return {} }
	return C_Bytes{ptr = raw_data(s), len = c.size_t(len(s))}
}

c_bytes_to_slice :: proc(b: C_Bytes) -> []u8 {
	if b.ptr == nil || b.len == 0 { return nil }
	return b.ptr[:int(b.len)]
}

c_owned_to_slice :: proc(b: C_Owned_Bytes) -> []u8 {
	if b.ptr == nil || b.len == 0 { return nil }
	return b.ptr[:int(b.len)]
}

// Allocate an owned crane-mock buffer initialized with `data` for returning from C hooks.
c_alloc_copy_bytes :: proc(data: []u8) -> C_Owned_Bytes {
	if len(data) == 0 { return {} }
	out := crane_alloc_bytes(c.size_t(len(data)))
	if out.ptr == nil || out.len < c.size_t(len(data)) { return {} }
	mem.copy(out.ptr, raw_data(data), len(data))
	return out
}

c_alloc_copy_string :: proc(s: string) -> C_Owned_Bytes {
	if len(s) == 0 { return {} }
	return c_alloc_copy_bytes(transmute([]u8)s)
}

crane_version_string :: proc() -> string {
	return string(crane_mock_version())
}
