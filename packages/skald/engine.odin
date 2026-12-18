package fyre_skald

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sync"
import bridge "fyre:bridge"
import sk "gui:skald"

// Strictly unidirectional upward UI action union (`SPEC.md` §4.1 & §7.4).
// Widgets ONLY dispatch these upward; NO client-side DOM attribute mutation exists anywhere!
Fyre_Msg_Activate :: struct {
	node_id: bridge.Node_ID,
}

Fyre_Msg_Text_Edit :: struct {
	node_id:   bridge.Node_ID,
	new_value: string,
	sel_start: i32,
	sel_end:   i32,
}

Fyre_Msg_Bool_Edit :: struct {
	node_id:   bridge.Node_ID,
	new_value: bool,
}

Fyre_Msg_Selection_Edit :: struct {
	node_id:   bridge.Node_ID,
	new_value: string,
}

Fyre_Msg_Numeric_Edit :: struct {
	node_id:   bridge.Node_ID,
	new_value: f64,
}

Fyre_Msg_Date_Edit :: struct {
	node_id: bridge.Node_ID,
	iso8601: string,
}

Fyre_Msg_Color_Edit :: struct {
	node_id:   bridge.Node_ID,
	css_value: string,
}

Fyre_Msg_Custom_Event :: struct {
	node_id:     bridge.Node_ID,
	name:        string,
	detail_json: string,
}

Fyre_Msg_Link_Click :: struct {
	node_id: bridge.Node_ID,
	href:    string,
}

Fyre_Msg_Share_Click :: struct {
	node_id: bridge.Node_ID,
	url:     string,
	title:   string,
}

Fyre_Msg_Lifecycle_Action :: struct {
	action: string, // "retry" | "reload" | "back"
}

Fyre_Msg_Dialog_Response :: struct {
	request_id: u64,
	accepted:   bool,
	text:       string,
}

Fyre_Msg_Noop :: struct{}

Fyre_Skald_Msg :: union {
	Fyre_Msg_Noop,
	Fyre_Msg_Activate,
	Fyre_Msg_Text_Edit,
	Fyre_Msg_Bool_Edit,
	Fyre_Msg_Selection_Edit,
	Fyre_Msg_Numeric_Edit,
	Fyre_Msg_Date_Edit,
	Fyre_Msg_Color_Edit,
	Fyre_Msg_Custom_Event,
	Fyre_Msg_Link_Click,
	Fyre_Msg_Share_Click,
	Fyre_Msg_Lifecycle_Action,
	Fyre_Msg_Dialog_Response,
}

// Per-node transient UI animation / layout metadata (NEVER DOM attributes).
Node_Anim_State :: struct {
	width_spring:  Spring_State,
	height_spring: Spring_State,
	initialized:   bool,
}

Fyre_Engine :: struct {
	allocator:       runtime.Allocator,
	started:         bool,
	shutdown_called: bool,
	preset:          Desktop_Preset,
	is_dark:         bool,
	reduced_motion:  bool,
	viewport_w:      f64,
	viewport_h:      f64,
	scale_factor:    f64,
	active_tab:      bridge.Tab_ID,

	host:            bridge.Mock_Host,
	store:           bridge.Fyre_Node_Store,
	geometry:        bridge.Geometry_Snapshot,
	diagnostics:     Diagnostics_Hub,
	registry:        Element_Registry,
	modifiers:       Modifier_Parser,
	capabilities:    Capability_Registry,
	navigation:      Navigation_Coordinator,
	lifecycle:       Lifecycle_Manager,
	fonts:           Font_Registry,
	images:          Image_Registry,

	// Rendering / interactive counters (for non-hollow multi-frame identity & diff proofs!)
	commit_count:         u64,
	incremental_commits:  u64,
	full_reset_commits:   u64,
	frame_count:          u64,
	node_springs:         map[bridge.Node_ID]Node_Anim_State,
	scroll_offsets:       map[bridge.Node_ID]f64,
	rendered_widgets_ids: map[bridge.Node_ID]u64, // node_id -> native skald Widget_ID
	mutex:                sync.Mutex,

	// Optional hook invoked whenever a navigation completes or route changes
	on_route_changed: proc(user: rawptr, url: string, title: string),
	route_user:       rawptr,
}

engine_init :: proc(
	e: ^Fyre_Engine,
	mode := bridge.C_Host_Mode.Local_VML,
	cache_dir := "",
	use_os_clipboard := false,
	allocator := context.allocator,
) -> bool {
	e^ = Fyre_Engine{
		allocator            = allocator,
		preset               = default_host_preset(),
		is_dark              = true,
		viewport_w           = 1280,
		viewport_h           = 800,
		scale_factor         = 2.0,
		node_springs         = make(map[bridge.Node_ID]Node_Anim_State, 16, allocator),
		scroll_offsets       = make(map[bridge.Node_ID]f64, 16, allocator),
		rendered_widgets_ids = make(map[bridge.Node_ID]u64, 64, allocator),
	}

	if !bridge.mock_host_init(&e.host, mode, DIALECT, allocator) {
		return false
	}
	if !bridge.geometry_create(&e.geometry) {
		bridge.mock_host_destroy(&e.host)
		return false
	}

	bridge.node_store_init(&e.store, allocator)
	diagnostics_hub_init(&e.diagnostics, allocator)
	element_registry_init(&e.registry, allocator)
	modifier_parser_init(&e.modifiers, allocator)
	capability_registry_init(&e.capabilities, use_os_clipboard, allocator)
	nav_coordinator_init(&e.navigation, allocator)
	lifecycle_manager_init(&e.lifecycle, cache_dir, allocator)
	font_registry_init(&e.fonts, allocator)
	image_registry_init(&e.images, allocator)

	// Wire host event delegate, capability hook, native function hook, and @supports probe
	bridge.mock_host_set_delegate(&e.host, engine_on_host_event, e)
	bridge.mock_host_set_capability_hook(&e.host, engine_on_capability_invoke, e)
	bridge.mock_host_set_native_function_hook(&e.host, engine_on_native_function, e)
	return true
}

// Clean shutdown flushing storage, breaking callback cycles, and freeing all resources (`SPEC.md` §4.3 & §10.5).
engine_destroy :: proc(e: ^Fyre_Engine, renderer: ^sk.Renderer = nil) {
	if !e.shutdown_called {
		engine_shutdown(e)
	}
	bridge.mock_host_destroy(&e.host)
	bridge.geometry_destroy(&e.geometry)
	bridge.node_store_destroy(&e.store)
	diagnostics_hub_destroy(&e.diagnostics)
	element_registry_destroy(&e.registry)
	modifier_parser_destroy(&e.modifiers)
	capability_registry_destroy(&e.capabilities)
	nav_coordinator_destroy(&e.navigation)
	lifecycle_manager_destroy(&e.lifecycle)
	font_registry_destroy(&e.fonts)
	image_registry_destroy(&e.images, renderer)
	delete(e.node_springs)
	delete(e.scroll_offsets)
	delete(e.rendered_widgets_ids)
}

engine_shutdown :: proc(e: ^Fyre_Engine) {
	if e.shutdown_called { return }
	e.shutdown_called = true
	bridge.mock_host_flush_storage(&e.host)
	lifecycle_manager_flush(&e.lifecycle)
	bridge.mock_host_shutdown(&e.host)
}

// Boot-freeze `DialectManifest` + publish truthful capabilities & initial profile BEFORE creating tabs (`SPEC.md` §3.4–§3.5).
engine_start :: proc(e: ^Fyre_Engine) -> bridge.C_Status {
	if e.started { return .OK }

	element_registry_freeze(&e.registry)

	mod_names := modifier_parser_supported_names(&e.modifiers, e.allocator)
	defer bridge.free_string_slice(mod_names, e.allocator)
	cap_ids := capability_registry_ids(&e.capabilities, e.allocator)
	defer bridge.free_string_slice(cap_ids, e.allocator)

	// 1. Register boot-frozen DialectManifest into Crane mock host
	manifest := element_registry_build_manifest(&e.registry, mod_names, cap_ids, e.allocator)
	defer bridge.dialect_manifest_destroy(&manifest, e.allocator)
	if st := bridge.mock_host_register_dialect_manifest(&e.host, manifest); st != .OK {
		diagnostics_emit(&e.diagnostics, bridge.DIAG_BRIDGE_PROTOCOL, .Error, "bridge",
			fmt.tprintf("Failed to register DialectManifest with crane-mock: %v", st))
		return st
	}

	// 2. Register dynamic capability IDs on host
	for cid in cap_ids {
		bridge.mock_host_register_capability_id(&e.host, cid)
	}

	// 3. Publish truthful DialectCapabilities + lock-free `@supports` signature probe
	caps := element_registry_build_capabilities(&e.registry, mod_names, true, e.allocator)
	defer bridge.dialect_capabilities_destroy(&caps, e.allocator)
	bridge.mock_host_set_dialect_capabilities(&e.host, caps, engine_supports_probe, e)

	// 4. Push initial concrete ClientProfile & UserPreferences
	engine_push_profile_and_prefs(e)

	if st := bridge.mock_host_start(&e.host); st != .OK {
		return st
	}
	e.started = true
	return .OK
}

// Register an opt-in Layer-3 or custom capability dynamically (even after `engine_start`, `SPEC.md` §3.5).
engine_register_capability :: proc(e: ^Fyre_Engine, id: string, cb: Capability_Handler_Fn, user: rawptr) {
	capability_registry_register(&e.capabilities, id, cb, user)
	bridge.mock_host_register_capability_id(&e.host, id)
}

engine_unregister_capability :: proc(e: ^Fyre_Engine, id: string) {
	capability_registry_unregister(&e.capabilities, id)
	bridge.mock_host_unregister_capability_id(&e.host, id)
}

engine_create_tab :: proc(e: ^Fyre_Engine, initial_url := "") -> (bridge.Tab_ID, bridge.C_Status) {
	tid, st := bridge.mock_host_create_tab(&e.host, initial_url)
	if st == .OK {
		e.active_tab = tid
		bridge.mock_host_set_viewport(&e.host, tid, bridge.C_Viewport_Metrics{
			width           = e.viewport_w,
			height          = e.viewport_h,
			scale_factor    = e.scale_factor,
			refresh_rate_hz = 60.0,
		})
		bridge.mock_host_set_css_env(&e.host, tid, bridge.CSS_Env{})
	}
	return tid, st
}

engine_navigate :: proc(e: ^Fyre_Engine, raw_url: string) -> bool {
	clean, err := bridge.sanitize_url(raw_url, .Navigation)
	if err != .None {
		diagnostics_emit(&e.diagnostics, bridge.DIAG_ATTR_SANITIZED, .Warning, "attribute",
			fmt.tprintf("Blocked unsafe navigation URL '%s' (%v).", raw_url, err))
		return false
	}
	if e.active_tab == 0 {
		tid, st := engine_create_tab(e, clean)
		return st == .OK && tid != 0
	}
	bridge.mock_host_navigate(&e.host, e.active_tab, clean)
	return true
}

engine_reload :: proc(e: ^Fyre_Engine) {
	if e.active_tab == 0 { return }
	bridge.mock_host_reload(&e.host, e.active_tab)
}

engine_go_history :: proc(e: ^Fyre_Engine, delta: i64) {
	if e.active_tab == 0 { return }
	bridge.mock_host_go_history(&e.host, e.active_tab, nav_coordinator_clamp_delta(delta))
}

// Live resize observer (`SPEC.md` §10.5) — NEVER clobbers user-selected Light/Dark theme!
engine_set_viewport :: proc(e: ^Fyre_Engine, width, height, scale: f64) {
	if width <= 0 || height <= 0 { return }
	e.viewport_w = width
	e.viewport_h = height
	if scale > 0 { e.scale_factor = scale }

	metrics := bridge.C_Viewport_Metrics{
		width           = e.viewport_w,
		height          = e.viewport_h,
		scale_factor    = e.scale_factor,
		refresh_rate_hz = 60.0,
	}
	bridge.geometry_update_viewport(&e.geometry, metrics)
	if e.active_tab != 0 {
		bridge.mock_host_set_viewport(&e.host, e.active_tab, metrics)
	}
	engine_push_profile_and_prefs(e)
}

engine_set_theme :: proc(e: ^Fyre_Engine, is_dark: bool) {
	e.is_dark = is_dark
	engine_push_profile_and_prefs(e)
}

engine_set_preset :: proc(e: ^Fyre_Engine, preset: Desktop_Preset) {
	e.preset = preset
	engine_push_profile_and_prefs(e)
}

engine_set_reduced_motion :: proc(e: ^Fyre_Engine, reduced: bool) {
	e.reduced_motion = reduced
	engine_push_profile_and_prefs(e)
}

engine_push_profile_and_prefs :: proc(e: ^Fyre_Engine) {
	prof := build_client_profile(
		e.preset,
		e.is_dark,
		int(e.viewport_w),
		int(e.viewport_h),
		f32(e.scale_factor),
		e.reduced_motion,
		e.allocator,
	)
	defer bridge.client_profile_destroy(&prof, e.allocator)
	bridge.mock_host_set_client_profile(&e.host, prof)
	bridge.mock_host_set_preferences(&e.host, bridge.User_Preferences{
		color_scheme   = .Dark if e.is_dark else .Light,
		reduced_motion = e.reduced_motion,
		high_contrast  = false,
	})
}

engine_handle_memory_pressure :: proc(e: ^Fyre_Engine, level: u8) {
	bridge.node_store_shrink_if_needed(&e.store)
	bridge.mock_host_notify_memory_pressure(&e.host, level)
}

// ---- Strictly Unidirectional Upward Event Dispatch (`SPEC.md` §4.1 & §7.4) ----

engine_handle_ui_msg :: proc(e: ^Fyre_Engine, msg: Fyre_Skald_Msg) {
	if e == nil || e.shutdown_called { return }

	switch v in msg {
	case Fyre_Msg_Noop:
		return

	case Fyre_Msg_Lifecycle_Action:
		switch v.action {
		case "retry":
			lifecycle_manager_set_connection_state(&e.lifecycle, bridge.Connection_State{tag = .Connected})
			engine_reload(e)
		case "reload":
			lifecycle_manager_set_connection_state(&e.lifecycle, bridge.Connection_State{tag = .Connected})
			engine_reload(e)
		case "back":
			lifecycle_manager_set_connection_state(&e.lifecycle, bridge.Connection_State{tag = .Connected})
			engine_go_history(e, -1)
		}
		return

	case Fyre_Msg_Dialog_Response:
		if nav_coordinator_pop_dialog_by_id(&e.navigation, v.request_id) {
			resp := bridge.Dialog_Response{accepted = v.accepted}
			if len(v.text) > 0 { resp.text = v.text }
			bridge.mock_host_respond_dialog(&e.host, v.request_id, resp)
		}
		return

	case Fyre_Msg_Activate:
		if !engine_can_dispatch_interactive(e, v.node_id) { return }
		bridge.mock_host_dispatch_input(&e.host, e.active_tab, bridge.Input_Activate{node_id = v.node_id})

	case Fyre_Msg_Link_Click:
		if !engine_can_dispatch_interactive(e, v.node_id) { return }
		// Mandatory `SafeAttributes::sanitizeUrl()` on EVERY `<Link>` click (`SPEC.md` §5.3)!
		clean, uerr := bridge.sanitize_url(v.href, .Link)
		if uerr != .None {
			diagnostics_emit(&e.diagnostics, bridge.DIAG_ATTR_SANITIZED, .Warning, "attribute",
				fmt.tprintf("Blocked unsafe <Link> destination '%s' (%v).", v.href, uerr),
				fmt.tprintf("<Link#%d>", v.node_id))
			return
		}
		bridge.mock_host_dispatch_input(&e.host, e.active_tab, bridge.Input_Activate{node_id = v.node_id})
		if strings.has_prefix(clean, "/") || strings.has_prefix(clean, "https://fyre.local") {
			_ = engine_navigate(e, clean)
		}

	case Fyre_Msg_Share_Click:
		if !engine_can_dispatch_interactive(e, v.node_id) { return }
		b := strings.builder_make(0, 128, context.temp_allocator)
		strings.write_string(&b, `{"title":`)
		bridge.write_json_escaped_string(&b, v.title)
		if len(v.url) > 0 {
			strings.write_string(&b, `,"url":`)
			bridge.write_json_escaped_string(&b, v.url)
		}
		strings.write_byte(&b, '}')
		res, _ := bridge.mock_host_invoke_capability(&e.host, bridge.CAP_SHARE, "share", strings.to_string(b), e.allocator)
		delete(res, e.allocator)
		bridge.mock_host_dispatch_input(&e.host, e.active_tab, bridge.Input_Activate{node_id = v.node_id})

	case Fyre_Msg_Text_Edit:
		if !engine_can_dispatch_interactive(e, v.node_id) { return }
		// Strictly unidirectional: record local draft revision (NEVER mutate DOM attributes!) & emit EditControl.
		rev, s0, s1 := bridge.node_store_record_local_text_edit(&e.store, v.node_id, v.new_value, v.sel_start, v.sel_end)
		bridge.mock_host_dispatch_input(&e.host, e.active_tab, bridge.Input_Edit_Control{
			node_id       = v.node_id,
			state         = bridge.Control_State_Text{value = v.new_value, selection_start = s0, selection_end = s1},
			edit_revision = rev,
		})

	case Fyre_Msg_Bool_Edit:
		if !engine_can_dispatch_interactive(e, v.node_id) { return }
		bridge.mock_host_dispatch_input(&e.host, e.active_tab, bridge.Input_Edit_Control{
			node_id       = v.node_id,
			state         = bridge.Control_State_Checked{value = v.new_value},
			edit_revision = 1,
		})

	case Fyre_Msg_Selection_Edit:
		if !engine_can_dispatch_interactive(e, v.node_id) { return }
		vals := [1]string{v.new_value}
		bridge.mock_host_dispatch_input(&e.host, e.active_tab, bridge.Input_Edit_Control{
			node_id       = v.node_id,
			state         = bridge.Control_State_Selection{values = vals[:]},
			edit_revision = 1,
		})

	case Fyre_Msg_Numeric_Edit:
		if !engine_can_dispatch_interactive(e, v.node_id) { return }
		bridge.mock_host_dispatch_input(&e.host, e.active_tab, bridge.Input_Edit_Control{
			node_id       = v.node_id,
			state         = bridge.Control_State_Numeric{value = v.new_value},
			edit_revision = 1,
		})

	case Fyre_Msg_Date_Edit:
		if !engine_can_dispatch_interactive(e, v.node_id) { return }
		bridge.mock_host_dispatch_input(&e.host, e.active_tab, bridge.Input_Edit_Control{
			node_id       = v.node_id,
			state         = bridge.Control_State_Date{iso8601 = v.iso8601},
			edit_revision = 1,
		})

	case Fyre_Msg_Color_Edit:
		if !engine_can_dispatch_interactive(e, v.node_id) { return }
		bridge.mock_host_dispatch_input(&e.host, e.active_tab, bridge.Input_Edit_Control{
			node_id       = v.node_id,
			state         = bridge.Control_State_Color{css_value = v.css_value},
			edit_revision = 1,
		})

	case Fyre_Msg_Custom_Event:
		if !engine_can_dispatch_interactive(e, v.node_id) { return }
		if len(v.detail_json) > 0 && !bridge.validate_json_payload(v.detail_json) {
			diagnostics_emit(&e.diagnostics, bridge.DIAG_EVT_INVALID_JSON, .Warning, "event",
				fmt.tprintf("Dropped CustomEvent '%s' with invalid JSON payload.", v.name),
				fmt.tprintf("<node#%d>", v.node_id))
			return
		}
		det: Maybe(string) = nil
		if len(v.detail_json) > 0 { det = v.detail_json }
		bridge.mock_host_dispatch_input(&e.host, e.active_tab, bridge.Input_Custom_Event{
			node_id     = v.node_id,
			name        = v.name,
			detail_json = det,
		})
	}
}

@(private = "file")
engine_can_dispatch_interactive :: proc(e: ^Fyre_Engine, node_id: bridge.Node_ID) -> bool {
	if e.navigation.is_frozen_view {
		diagnostics_emit(&e.diagnostics, bridge.DIAG_EVT_SUPPRESSED, .Info, "event",
			"Suppressed interactive event on frozen navigation snapshot.",
			fmt.tprintf("<node#%d>", node_id))
		return false
	}
	if e.active_tab == 0 {
		diagnostics_emit(&e.diagnostics, bridge.DIAG_ENV_DETACHED, .Warning, "environment",
			"View interaction occurred outside an active FyreTabSession.")
		return false
	}
	node, exists := bridge.node_store_get(&e.store, node_id)
	if !exists {
		diagnostics_emit(&e.diagnostics, bridge.DIAG_EVT_SUPPRESSED, .Info, "event",
			"Suppressed interactive event targeting unmounted/stale node ID.",
			fmt.tprintf("<node#%d>", node_id))
		return false
	}
	if (node.interaction_states & bridge.INTERACTION_DISABLED) != 0 {
		diagnostics_emit(&e.diagnostics, bridge.DIAG_EVT_SUPPRESSED, .Info, "event",
			"Suppressed interactive event on disabled node.",
			fmt.tprintf("<%s#%d>", node.tag, node_id))
		return false
	}
	if d_val, has_d := bridge.fyre_node_attr(node, "disabled"); has_d && bridge.parse_presence_bool(d_val) {
		diagnostics_emit(&e.diagnostics, bridge.DIAG_EVT_SUPPRESSED, .Info, "event",
			"Suppressed interactive event on disabled node attribute.",
			fmt.tprintf("<%s#%d>", node.tag, node_id))
		return false
	}
	return true
}

// ---- Host Callback Trampolines (all executed outside crane-mock locks!) ----

@(private = "file")
engine_supports_probe :: proc(user: rawptr, stmt: string) -> bool {
	e := (^Fyre_Engine)(user)
	if e == nil { return false }
	return probe_supports_modifier(&e.modifiers, stmt)
}

@(private = "file")
engine_on_capability_invoke :: proc(user: rawptr, cap_id: string, method: string, payload_json: string, allocator: runtime.Allocator) -> string {
	e := (^Fyre_Engine)(user)
	if e == nil { return strings.clone(`{"error":"engine_unavailable"}`, allocator) }
	return capability_registry_invoke(&e.capabilities, cap_id, method, payload_json, allocator)
}

@(private = "file")
engine_on_native_function :: proc(user: rawptr, tab_id: bridge.Tab_ID, node_id: bridge.Node_ID, fn_name: string, arg_json: string, allocator: runtime.Allocator) -> string {
	e := (^Fyre_Engine)(user)
	if e == nil { return strings.clone(`{"error":"engine_unavailable"}`, allocator) }
	res, ok := element_registry_invoke_native_function(&e.registry, tab_id, node_id, fn_name, arg_json, allocator)
	if !ok {
		return fmt.aprintf(`{{"error":"unknown_native_function","name":"%s"}}`, fn_name, allocator = allocator)
	}
	return res
}

@(private = "file")
engine_on_host_event :: proc(user: rawptr, kind: bridge.C_Event_Kind, tab_id: bridge.Tab_ID, payload: []u8) {
	e := (^Fyre_Engine)(user)
	if e == nil { return }
	dec := bridge.wire_decoder_init(payload)

	switch kind {
	case .Render_Commit:
		commit, werr := bridge.wire_read_render_commit(&dec, e.allocator)
		if werr != .None {
			diagnostics_emit(&e.diagnostics, bridge.DIAG_BRIDGE_PROTOCOL, .Error, "bridge",
				fmt.tprintf("Malformed RenderCommit wire frame (%v); requesting resync.", werr))
			bridge.mock_host_request_resync(&e.host, tab_id)
			return
		}
		defer bridge.render_commit_destroy(&commit, e.allocator)

		is_resync := e.store.needs_resync
		outcome := bridge.node_store_apply_commit(&e.store, &commit, is_resync)
		defer bridge.commit_outcome_destroy(&outcome, e.allocator)

		switch outcome.status {
		case .Applied:
			e.commit_count += 1
			if outcome.document_reset {
				e.full_reset_commits += 1
				bridge.geometry_reset(&e.geometry)
				clear(&e.scroll_offsets)
			} else {
				e.incremental_commits += 1
				for rid in outcome.removed_ids {
					bridge.geometry_remove_node(&e.geometry, rid)
					delete_key(&e.scroll_offsets, rid)
					delete_key(&e.rendered_widgets_ids, rid)
				}
			}
			for sc in outcome.scroll_commands {
				if sc.kind == .Scroll_To {
					e.scroll_offsets[sc.node_id] = sc.y
					bridge.geometry_update_scroll(&e.geometry, sc.node_id, bridge.C_Scroll_Metrics{
						offset_x        = sc.x,
						offset_y        = sc.y,
						content_width   = e.viewport_w,
						content_height  = e.viewport_h * 2,
						viewport_width  = e.viewport_w,
						viewport_height = e.viewport_h,
					})
				}
			}
		case .Ignored_Duplicate:
		case .Rejected:
			if d, has_d := outcome.diagnostic.?; has_d {
				diagnostics_emit(&e.diagnostics, d.code, d.severity, d.category, d.message)
			}
			if outcome.needs_resync {
				bridge.mock_host_request_resync(&e.host, tab_id)
			}
		}

	case .Navigation:
		nav, werr := bridge.wire_read_navigation_event(&dec, e.allocator)
		if werr != .None { return }
		defer bridge.navigation_event_destroy(&nav, e.allocator)
		nav_coordinator_on_navigation(&e.navigation, nav)
		lifecycle_manager_set_connection_state(&e.lifecycle, bridge.Connection_State{tag = .Connected}, nav.url)
		if e.on_route_changed != nil {
			e.on_route_changed(e.route_user, e.navigation.current_url, e.navigation.current_title)
		}

	case .Dialog_Request:
		req, werr := bridge.wire_read_dialog_request(&dec, e.allocator)
		if werr != .None { return }
		defer bridge.dialog_request_destroy(&req, e.allocator)
		nav_coordinator_enqueue_dialog(&e.navigation, req)

	case .Console:
		cev, werr := bridge.wire_read_console_event(&dec, e.allocator)
		if werr != .None { return }
		defer delete(cev.message, e.allocator)
		sev := bridge.Diagnostic_Severity.Info
		if cev.level == .Warn { sev = .Warning } else if cev.level == .Error { sev = .Error }
		diagnostics_emit(&e.diagnostics, bridge.DIAG_CONSOLE, sev, "console", cev.message)

	case .Navigation_Failure:
		fail, werr := bridge.wire_read_navigation_failure(&dec, e.allocator)
		if werr != .None { return }
		defer bridge.navigation_failure_destroy(&fail, e.allocator)
		nav_coordinator_on_failure(&e.navigation, fail, &e.diagnostics)
		lifecycle_manager_set_connection_state(&e.lifecycle, bridge.Connection_State{
			tag     = .Error,
			failure = fail,
		}, fail.url)

	case .Connection_State:
		cs, werr := bridge.wire_read_connection_state(&dec, e.allocator)
		if werr != .None { return }
		defer bridge.connection_state_destroy(&cs, e.allocator)
		lifecycle_manager_set_connection_state(&e.lifecycle, cs, e.navigation.current_url)

	case .Font_Face:
		ff, werr := bridge.wire_read_font_face_payload(&dec, false, e.allocator)
		if werr != .None { return }
		defer bridge.font_face_payload_destroy(&ff, e.allocator)
		ok, _ := font_registry_register_payload(&e.fonts, ff, &e.diagnostics, nil)
		// Dispatch `<FontFace>` load/error event upward if node_id != 0 (`SPEC.md` §10.1)
		if ff.node_id != 0 && e.active_tab != 0 {
			evt_name := "load" if ok else "error"
			bridge.mock_host_dispatch_input(&e.host, e.active_tab, bridge.Input_Custom_Event{
				node_id = ff.node_id,
				name    = evt_name,
			})
		}
	}
}
