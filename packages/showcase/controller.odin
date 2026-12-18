package fyre_showcase

import "base:runtime"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:time"
import bridge "fyre:bridge"
import fyre "fyre:skald"
import sk "gui:skald"

Source_Tab :: enum u8 {
	VML        = 0,
	Skald_VSS  = 1,
	Tokens_VSS = 2,
}

Syntax_Token_Kind :: enum u8 {
	Plain,
	Tag_Or_At,
	Attr_Or_Prop,
	String_Val,
	Comment,
	Number_Or_Color,
	Punctuation,
}

Syntax_Token :: struct {
	text: string,
	kind: Syntax_Token_Kind,
}

Showcase_Forms_State :: struct {
	name:      string,
	secret:    string,
	search:    string,
	qty:       f64,
	terms:     bool,
	alerts:    bool,
	tier:      string,
	region:    string,
	density:   string,
	volume:    f64,
	step_idx:  f64,
	rating:    f64,
	date_iso:  string,
	time_iso:  string,
	color_hex: string,
	revisions: u64,
}

Showcase_Controller :: struct {
	allocator:         runtime.Allocator,
	engine:            fyre.Fyre_Engine,
	current_route:     string,
	current_vml:       string,
	last_accept:       string,
	show_inspector:    bool,
	source_tab:        Source_Tab,
	copied_notice:     string,

	// Showcase interactive server-side state (strictly owned by Crane / mock host hooks!)
	counter_val:       int,
	counter_diffs:     u64,
	progress_val:      f64,
	anim_expanded:     bool,
	sheet_open:        bool,
	cover_open:        bool,
	next_dialog_id:    u64,
	last_dialog_note:  string,
	bench_runs:        u64,
	forms:             Showcase_Forms_State,
}

@(private = "file")
EMBEDDED_FYRE_PREVIEW_PNG :: #load("../../assets/fyre-preview.png")

@(private = "file")
faulty_demo_view_builder :: proc(
	_: rawptr,
	_: ^bridge.Fyre_Node,
	_: ^fyre.Resolved_Style,
	_: ^sk.Ctx(fyre.Fyre_Skald_Msg),
) -> (sk.View, string, bool) {
	return {}, "FaultyDemoView intentionally faulted — isolated without affecting sibling views.", false
}

showcase_controller_init :: proc(
	ctrl: ^Showcase_Controller,
	initial_route := "/counter",
	dark_theme := true,
	open_inspector := false,
	use_os_clipboard := false,
	allocator := context.allocator,
) -> bool {
	ctrl^ = Showcase_Controller{
		allocator      = allocator,
		current_route  = strings.clone(normalize_route_path(initial_route), allocator),
		show_inspector = open_inspector,
		source_tab     = .VML,
		progress_val   = 0.65,
		next_dialog_id = 1,
		forms = Showcase_Forms_State{
			name      = strings.clone("Ada Lovelace", allocator),
			secret    = strings.clone("fyre_sk_live_99", allocator),
			search    = strings.clone("", allocator),
			qty       = 4,
			terms     = true,
			alerts    = true,
			tier      = strings.clone("Pro", allocator),
			region    = strings.clone("US-East", allocator),
			density   = strings.clone("Cozy", allocator),
			volume    = 72,
			step_idx  = 2,
			rating    = 5,
			date_iso  = strings.clone("2026-12-18", allocator),
			time_iso  = strings.clone("14:30", allocator),
			color_hex = strings.clone("#ea580c", allocator),
		},
	}

	if !fyre.engine_init(&ctrl.engine, .Local_VML, "", use_os_clipboard, allocator) {
		return false
	}
	ctrl.engine.is_dark = dark_theme

	// Register bundled raster showcase assets (pre-decode <= 4096x4096 enforced by Image_Registry)
	fyre.image_registry_register_static(&ctrl.engine.images, "assets/fyre-preview.png", EMBEDDED_FYRE_PREVIEW_PNG)

	// Register FaultyDemoView BEFORE boot freeze so it participates truthfully in DialectManifest.
	_ = fyre.element_registry_register(
		&ctrl.engine.registry,
		bridge.Element_Definition_Spec{tag_name = "FaultyDemoView"},
		&ctrl.engine.diagnostics,
		false,
		faulty_demo_view_builder,
		nil,
	)

	// Register stylesheets (`text/vss` + `text/skald+vss`)
	_ = bridge.mock_host_register_stylesheet(&ctrl.engine.host, "/styles/tokens.vss", bridge.VSS_GENERIC_MEDIA_TYPE, TOKENS_VSS, true)
	_ = bridge.mock_host_register_stylesheet(&ctrl.engine.host, "/styles/skald.vss", fyre.VSS_MEDIA_TYPE, SKALD_VSS, true)

	// Register all static routes + navigation stack sub-routes
	for r in SHOWCASE_ROUTES {
		if r.path == "/desktop-native" { continue }
		_ = bridge.mock_host_register_route(&ctrl.engine.host, r.path, static_vml_for_route(r.path), true)
	}
	_ = bridge.mock_host_register_route(&ctrl.engine.host, "/navigation/detail-1", VML_NAV_DETAIL_1, true)
	_ = bridge.mock_host_register_route(&ctrl.engine.host, "/navigation/detail-2", VML_NAV_DETAIL_2, true)
	_ = bridge.mock_host_register_route(&ctrl.engine.host, "/", VML_COUNTER, true)

	// Register dynamic `/desktop-native` (and `/device-native` alias) backed by real RFC 9110 Accept header!
	_ = bridge.mock_host_register_dynamic_route(&ctrl.engine.host, "/desktop-native", showcase_dynamic_desktop_route, ctrl, true)
	_ = bridge.mock_host_register_dynamic_route(&ctrl.engine.host, "/device-native", showcase_dynamic_desktop_route, ctrl, true)

	// Wire upward Input_Hook + route change callback
	bridge.mock_host_set_input_hook(&ctrl.engine.host, showcase_input_hook, ctrl)
	ctrl.engine.on_route_changed = showcase_on_route_changed
	ctrl.engine.route_user = ctrl

	if st := fyre.engine_start(&ctrl.engine); st != .OK {
		fyre.engine_destroy(&ctrl.engine)
		return false
	}

	// Open initial tab & navigate to initial route
	url := route_full_url(ctrl.current_route, context.temp_allocator)
	if _, st := fyre.engine_create_tab(&ctrl.engine, url); st != .OK {
		fyre.engine_destroy(&ctrl.engine)
		return false
	}
	showcase_refresh_active_vml(ctrl)
	return true
}

showcase_controller_destroy :: proc(ctrl: ^Showcase_Controller, renderer: ^sk.Renderer = nil) {
	fyre.engine_shutdown(&ctrl.engine)
	fyre.engine_destroy(&ctrl.engine, renderer)
	delete(ctrl.current_route, ctrl.allocator)
	delete(ctrl.current_vml, ctrl.allocator)
	delete(ctrl.last_accept, ctrl.allocator)
	delete(ctrl.copied_notice, ctrl.allocator)
	delete(ctrl.last_dialog_note, ctrl.allocator)
	delete(ctrl.forms.name, ctrl.allocator)
	delete(ctrl.forms.secret, ctrl.allocator)
	delete(ctrl.forms.search, ctrl.allocator)
	delete(ctrl.forms.tier, ctrl.allocator)
	delete(ctrl.forms.region, ctrl.allocator)
	delete(ctrl.forms.density, ctrl.allocator)
	delete(ctrl.forms.date_iso, ctrl.allocator)
	delete(ctrl.forms.time_iso, ctrl.allocator)
	delete(ctrl.forms.color_hex, ctrl.allocator)
}

showcase_navigate :: proc(ctrl: ^Showcase_Controller, raw_path: string) -> bool {
	norm := normalize_route_path(raw_path)
	delete(ctrl.current_route, ctrl.allocator)
	ctrl.current_route = strings.clone(norm, ctrl.allocator)
	// Reset transient route-scoped overlay flags on fresh navigation
	ctrl.sheet_open = false
	ctrl.cover_open = false
	url := route_full_url(norm, context.temp_allocator)
	ok := fyre.engine_navigate(&ctrl.engine, url)
	showcase_refresh_active_vml(ctrl)
	return ok
}

showcase_reload :: proc(ctrl: ^Showcase_Controller) {
	fyre.engine_reload(&ctrl.engine)
	showcase_refresh_active_vml(ctrl)
}

showcase_set_theme :: proc(ctrl: ^Showcase_Controller, dark: bool) {
	fyre.engine_set_theme(&ctrl.engine, dark)
	if ctrl.current_route == "/desktop-native" {
		showcase_reload(ctrl)
	}
}

showcase_toggle_reduced_motion :: proc(ctrl: ^Showcase_Controller) {
	fyre.engine_set_reduced_motion(&ctrl.engine, !ctrl.engine.reduced_motion)
	if ctrl.current_route == "/animations" {
		emit_animation_status(ctrl, ctrl.engine.active_tab)
	} else if ctrl.current_route == "/desktop-native" {
		showcase_reload(ctrl)
	}
}

showcase_set_preset :: proc(ctrl: ^Showcase_Controller, preset: fyre.Desktop_Preset) {
	fyre.engine_set_preset(&ctrl.engine, preset)
	if ctrl.current_route == "/desktop-native" {
		showcase_reload(ctrl)
	}
}

showcase_active_source_text :: proc(ctrl: ^Showcase_Controller) -> string {
	switch ctrl.source_tab {
	case .VML:        return ctrl.current_vml
	case .Skald_VSS:  return SKALD_VSS
	case .Tokens_VSS: return TOKENS_VSS
	}
	return ctrl.current_vml
}

// Copies the active Source Inspector tab through real `fyre.clipboard` capability!
showcase_copy_active_source :: proc(ctrl: ^Showcase_Controller) -> bool {
	src := showcase_active_source_text(ctrl)
	b := strings.builder_make(0, len(src) + 24, context.temp_allocator)
	strings.write_string(&b, `{"text":`)
	write_json_escaped(&b, src)
	strings.write_byte(&b, '}')
	res, st := bridge.mock_host_invoke_capability(&ctrl.engine.host, bridge.CAP_CLIPBOARD, "write", strings.to_string(b), context.temp_allocator)
	ok := st == .OK && strings.contains(res, `"ok":true`)
	delete(ctrl.copied_notice, ctrl.allocator)
	if ok {
		tab_name := "VML"
		switch ctrl.source_tab {
		case .VML:        tab_name = "VML"
		case .Skald_VSS:  tab_name = "skald.vss"
		case .Tokens_VSS: tab_name = "tokens.vss"
		}
		ctrl.copied_notice = fmt.aprintf("Copied %s (%d bytes)", tab_name, len(src), allocator = ctrl.allocator)
	} else {
		ctrl.copied_notice = strings.clone("Clipboard write failed", ctrl.allocator)
	}
	return ok
}

showcase_refresh_active_vml :: proc(ctrl: ^Showcase_Controller) {
	if ctrl.current_route == "/desktop-native" {
		// Built inside dynamic route callback; ensure non-empty fallback if needed
		if len(ctrl.current_vml) == 0 {
			hdr, _ := bridge.mock_host_query_last_accept_header(&ctrl.engine.host, ctrl.engine.active_tab, context.temp_allocator)
			scheme := "dark" if ctrl.engine.is_dark else "light"
			caps := fyre.capability_registry_ids(&ctrl.engine.capabilities, context.temp_allocator)
			ctrl.current_vml = build_desktop_native_vml(
				hdr,
				fyre.desktop_preset_target(ctrl.engine.preset),
				ctrl.engine.viewport_w,
				ctrl.engine.viewport_h,
				ctrl.engine.scale_factor,
				scheme,
				ctrl.engine.reduced_motion,
				len(caps),
				ctrl.allocator,
			)
		}
		return
	}
	delete(ctrl.current_vml, ctrl.allocator)
	ctrl.current_vml = strings.clone(static_vml_for_route(ctrl.current_route), ctrl.allocator)
}

@(private = "file")
showcase_on_route_changed :: proc(user: rawptr, url: string, _: string) {
	ctrl := (^Showcase_Controller)(user)
	if ctrl == nil { return }
	norm := normalize_route_path(url)
	delete(ctrl.current_route, ctrl.allocator)
	ctrl.current_route = strings.clone(norm, ctrl.allocator)
	if hdr, st := bridge.mock_host_query_last_accept_header(&ctrl.engine.host, ctrl.engine.active_tab, ctrl.allocator); st == .OK {
		delete(ctrl.last_accept, ctrl.allocator)
		ctrl.last_accept = hdr
	}
	if norm != "/desktop-native" {
		delete(ctrl.current_vml, ctrl.allocator)
		ctrl.current_vml = strings.clone(static_vml_for_route(norm), ctrl.allocator)
	}
}

@(private = "file")
showcase_dynamic_desktop_route :: proc(user: rawptr, _: string, accept_header: string, _: bridge.Client_Profile, allocator: runtime.Allocator) -> string {
	ctrl := (^Showcase_Controller)(user)
	if ctrl == nil { return strings.clone(VML_COUNTER, allocator) }

	delete(ctrl.last_accept, ctrl.allocator)
	ctrl.last_accept = strings.clone(accept_header, ctrl.allocator)

	scheme := "dark" if ctrl.engine.is_dark else "light"
	caps := fyre.capability_registry_ids(&ctrl.engine.capabilities, context.temp_allocator)
	vml := build_desktop_native_vml(
		accept_header,
		fyre.desktop_preset_target(ctrl.engine.preset),
		ctrl.engine.viewport_w,
		ctrl.engine.viewport_h,
		ctrl.engine.scale_factor,
		scheme,
		ctrl.engine.reduced_motion,
		len(caps),
		allocator,
	)
	delete(ctrl.current_vml, ctrl.allocator)
	ctrl.current_vml = strings.clone(vml, ctrl.allocator)
	return vml
}

// ============================================================================
// Incremental RenderOp Helpers (Strictly Unidirectional Server Mutations!)
// ============================================================================

showcase_find_node_by_dom_id :: proc(store: ^bridge.Fyre_Node_Store, dom_id: string) -> (^bridge.Fyre_Node, bool) {
	for _, node in store.nodes {
		if id_attr, ok := bridge.fyre_node_attr(node, "id"); ok && id_attr == dom_id {
			return node, true
		}
	}
	return nil, false
}

@(private = "file")
make_label_op :: proc(store: ^bridge.Fyre_Node_Store, dom_id: string, new_text: string) -> (bridge.Render_Op, bool) {
	node, ok := showcase_find_node_by_dom_id(store, dom_id)
	if !ok { return nil, false }
	for cid in node.child_ids {
		if ch, has := bridge.node_store_get(store, cid); has && ch.kind == .Text {
			return bridge.Render_Op_Set_Text{node_id = ch.id, text = new_text}, true
		}
	}
	return bridge.Render_Op_Set_Attribute{node_id = node.id, name = "value", value = new_text}, true
}

@(private = "file")
emit_single_label :: proc(ctrl: ^Showcase_Controller, tab_id: bridge.Tab_ID, dom_id: string, new_text: string) {
	if op, ok := make_label_op(&ctrl.engine.store, dom_id, new_text); ok {
		ops := [1]bridge.Render_Op{op}
		_ = bridge.mock_host_emit_ops(&ctrl.engine.host, tab_id, ops[:])
	}
}

@(private = "file")
emit_animation_status :: proc(ctrl: ^Showcase_Controller, tab_id: bridge.Tab_ID) {
	motion := "Reduced Motion ACTIVE (instant snap, 0ms spring bypass)" if ctrl.engine.reduced_motion else "Spring Motion ACTIVE (stiffness=280, damping=24)"
	size_desc := "Expanded Surface (460x108)" if ctrl.anim_expanded else "Compact Surface (240x64)"
	status_txt := fmt.tprintf("%s · Card: %s", motion, size_desc)

	ops: [dynamic]bridge.Render_Op
	defer delete(ops)
	if card, ok := showcase_find_node_by_dom_id(&ctrl.engine.store, "anim-card"); ok {
		w_str := "460" if ctrl.anim_expanded else "240"
		h_str := "108" if ctrl.anim_expanded else "64"
		append(&ops, bridge.Render_Op_Set_Attribute{node_id = card.id, name = "width", value = w_str})
		append(&ops, bridge.Render_Op_Set_Attribute{node_id = card.id, name = "height", value = h_str})
	}
	if op1, ok1 := make_label_op(&ctrl.engine.store, "anim-card-label", size_desc); ok1 {
		append(&ops, op1)
	}
	if op2, ok2 := make_label_op(&ctrl.engine.store, "anim-status", status_txt); ok2 {
		append(&ops, op2)
	}
	if len(ops) > 0 {
		_ = bridge.mock_host_emit_ops(&ctrl.engine.host, tab_id, ops[:])
	}
}

@(private = "file")
emit_modal_state :: proc(ctrl: ^Showcase_Controller, tab_id: bridge.Tab_ID) {
	ops: [dynamic]bridge.Render_Op
	defer delete(ops)
	if sh, ok := showcase_find_node_by_dom_id(&ctrl.engine.store, "nav-sheet"); ok {
		append(&ops, bridge.Render_Op_Set_Attribute{node_id = sh.id, name = "presented", value = "true" if ctrl.sheet_open else "false"})
	}
	if cv, ok := showcase_find_node_by_dom_id(&ctrl.engine.store, "nav-cover"); ok {
		append(&ops, bridge.Render_Op_Set_Attribute{node_id = cv.id, name = "presented", value = "true" if ctrl.cover_open else "false"})
	}
	status := fmt.tprintf("Sheet: %s · FullScreenCover: %s", "OPEN" if ctrl.sheet_open else "closed", "OPEN" if ctrl.cover_open else "closed")
	if op, ok := make_label_op(&ctrl.engine.store, "nav-modal-status", status); ok {
		append(&ops, op)
	}
	if len(ops) > 0 {
		_ = bridge.mock_host_emit_ops(&ctrl.engine.host, tab_id, ops[:])
	}
}

@(private = "file")
emit_lifecycle_status :: proc(ctrl: ^Showcase_Controller, tab_id: bridge.Tab_ID, overlay_name: string) {
	offline := bridge.mock_host_is_simulated_offline(&ctrl.engine.host)
	txt := fmt.tprintf("Connectivity: %s · Active Overlay: %s · Cached origins: 1",
		"Offline" if offline else "Online", overlay_name)
	emit_single_label(ctrl, tab_id, "lifecycle-status", txt)
}

@(private = "file")
run_200_op_burst :: proc(ctrl: ^Showcase_Controller, tab_id: bridge.Tab_ID) -> f64 {
	ctrl.bench_runs += 1
	row_text_ids: [20]bridge.Node_ID
	found := 0
	for i in 0 ..< 20 {
		dom_id := fmt.tprintf("bench-row-%d", i)
		if node, ok := showcase_find_node_by_dom_id(&ctrl.engine.store, dom_id); ok {
			for cid in node.child_ids {
				if ch, has := bridge.node_store_get(&ctrl.engine.store, cid); has && ch.kind == .Text {
					row_text_ids[i] = ch.id
					found += 1
					break
				}
			}
		}
	}
	if found == 0 { return 0 }

	ops := make([dynamic]bridge.Render_Op, 0, 200, context.temp_allocator)
	for round in 0 ..< 10 {
		for i in 0 ..< 20 {
			if row_text_ids[i] == 0 { continue }
			txt := fmt.tprintf("Metric %02d: run #%d · op #%d", i, ctrl.bench_runs, round * 20 + i + 1)
			append(&ops, bridge.Render_Op_Set_Text{node_id = row_text_ids[i], text = txt})
		}
	}

	t0 := time.now()
	_ = bridge.mock_host_emit_ops(&ctrl.engine.host, tab_id, ops[:])
	elapsed_us := time.duration_microseconds(time.since(t0))

	summary := fmt.tprintf("Burst #%d: %d incremental RenderOps committed in %.1f us (%.2f us/op) · Full resets: %d",
		ctrl.bench_runs, len(ops), elapsed_us, elapsed_us / f64(max(len(ops), 1)), ctrl.engine.full_reset_commits)
	emit_single_label(ctrl, tab_id, "bench-result", summary)
	return elapsed_us
}

@(private = "file")
showcase_input_hook :: proc(user: rawptr, tab_id: bridge.Tab_ID, ev: bridge.Input_Event) {
	ctrl := (^Showcase_Controller)(user)
	if ctrl == nil { return }

	switch v in ev {
	case bridge.Input_Activate:
		node, ok := bridge.node_store_get(&ctrl.engine.store, v.node_id)
		if !ok { return }
		dom_id, _ := bridge.fyre_node_attr(node, "id")
		handle_activate_dom_id(ctrl, tab_id, dom_id)

	case bridge.Input_Edit_Control:
		node, ok := bridge.node_store_get(&ctrl.engine.store, v.node_id)
		if !ok { return }
		dom_id, _ := bridge.fyre_node_attr(node, "id")
		handle_edit_control(ctrl, tab_id, v.node_id, dom_id, v.state, v.edit_revision)

	case bridge.Input_Custom_Event:
		node, ok := bridge.node_store_get(&ctrl.engine.store, v.node_id)
		if !ok { return }
		dom_id, _ := bridge.fyre_node_attr(node, "id")
		handle_custom_event(ctrl, tab_id, node.id, dom_id, v.name, v.detail_json)

	case bridge.Input_Key, bridge.Input_IME, bridge.Input_Focus, bridge.Input_Hover:
	}
}

@(private = "file")
handle_activate_dom_id :: proc(ctrl: ^Showcase_Controller, tab_id: bridge.Tab_ID, dom_id: string) {
	switch dom_id {
	// /counter (incremental Set_Text diffs — ZERO full teardown!)
	case "btn-inc", "btn-dec", "btn-add5", "btn-reset":
		action := "increment"
		switch dom_id {
		case "btn-inc":   ctrl.counter_val += 1; action = "+1"
		case "btn-dec":   ctrl.counter_val -= 1; action = "-1"
		case "btn-add5":  ctrl.counter_val += 5; action = "+5"
		case "btn-reset": ctrl.counter_val = 0;  action = "reset"
		}
		ctrl.counter_diffs += 1
		ops: [dynamic]bridge.Render_Op
		defer delete(ops)
		if op1, ok1 := make_label_op(&ctrl.engine.store, "counter-value", fmt.tprintf("%d", ctrl.counter_val)); ok1 {
			append(&ops, op1)
		}
		if op2, ok2 := make_label_op(&ctrl.engine.store, "counter-commits",
			fmt.tprintf("Incremental diffs: %d · Full resets: %d · Last action: %s", ctrl.counter_diffs, ctrl.engine.full_reset_commits, action)); ok2 {
			append(&ops, op2)
		}
		if len(ops) > 0 {
			_ = bridge.mock_host_emit_ops(&ctrl.engine.host, tab_id, ops[:])
		}

	// /desktop-native presets
	case "preset-macos":   showcase_set_preset(ctrl, .MacOS)
	case "preset-linux":   showcase_set_preset(ctrl, .Linux)
	case "preset-windows": showcase_set_preset(ctrl, .Windows)
	case "preset-omarchy": showcase_set_preset(ctrl, .Omarchy)

	// /typography binary FontFace demo
	case "btn-font-sfnt":
		sfnt := []u8{0x00, 0x01, 0x00, 0x00, 0, 1, 0, 0, 0, 16, 0, 0}
		bridge.mock_host_emit_font_face(&ctrl.engine.host, bridge.Font_Face_Payload{
			family     = "FyreDemoSFNT",
			weight     = 500,
			font_bytes = sfnt,
		})
		emit_single_label(ctrl, tab_id, "font-status",
			fmt.tprintf("Registered binary SFNT FontFace 'FyreDemoSFNT' (registered faces: %d).", fyre.font_registry_count(&ctrl.engine.fonts)))
	case "btn-font-woff2":
		woff2 := []u8{'w', 'O', 'F', '2', 0, 1, 0, 0}
		bridge.mock_host_emit_font_face(&ctrl.engine.host, bridge.Font_Face_Payload{
			family     = "BlockedWoff2",
			weight     = 400,
			font_bytes = woff2,
		})
		emit_single_label(ctrl, tab_id, "font-status",
			fmt.tprintf("Rejected raw WOFF2 payload cleanly with FYRE-FONT-002 (count=%d).",
				fyre.diagnostics_count_code(&ctrl.engine.diagnostics, bridge.DIAG_FONT_UNDECODED_WOFF)))

	// /buttons
	case "act-primary", "act-secondary", "act-success", "act-danger", "act-plain":
		emit_single_label(ctrl, tab_id, "buttons-status",
			fmt.tprintf("Last action: %s activated via unidirectional Input_Activate (commit #%d)", dom_id, ctrl.engine.commit_count + 1))

	// /indicators
	case "btn-prog-plus", "btn-prog-reset":
		if dom_id == "btn-prog-plus" {
			ctrl.progress_val = min(ctrl.progress_val + 0.15, 1.0)
		} else {
			ctrl.progress_val = 0.10
		}
		ops: [dynamic]bridge.Render_Op
		defer delete(ops)
		if pnode, ok := showcase_find_node_by_dom_id(&ctrl.engine.store, "ind-progress"); ok {
			append(&ops, bridge.Render_Op_Set_Attribute{node_id = pnode.id, name = "value", value = fmt.tprintf("%.2f", ctrl.progress_val)})
		}
		pct := int(ctrl.progress_val * 100.0 + 0.5)
		if op1, ok1 := make_label_op(&ctrl.engine.store, "ind-progress-label", fmt.tprintf("%d%% complete", pct)); ok1 {
			append(&ops, op1)
		}
		if op2, ok2 := make_label_op(&ctrl.engine.store, "aria-live-status", fmt.tprintf("Progress updated to %d%% via incremental RenderOp.", pct)); ok2 {
			append(&ops, op2)
		}
		if len(ops) > 0 {
			_ = bridge.mock_host_emit_ops(&ctrl.engine.host, tab_id, ops[:])
		}

	// /animations
	case "btn-anim-size":
		ctrl.anim_expanded = !ctrl.anim_expanded
		emit_animation_status(ctrl, tab_id)
	case "btn-anim-reduce":
		showcase_toggle_reduced_motion(ctrl)

	// /navigation stack & modals & FIFO dialogs
	case "nav-push-1": showcase_navigate(ctrl, "/navigation/detail-1")
	case "nav-push-2": showcase_navigate(ctrl, "/navigation/detail-2")
	case "nav-back":   fyre.engine_go_history(&ctrl.engine, -1)
	case "nav-root":   showcase_navigate(ctrl, "/navigation")
	case "btn-open-sheet":
		ctrl.sheet_open = true
		emit_modal_state(ctrl, tab_id)
	case "btn-close-sheet":
		ctrl.sheet_open = false
		emit_modal_state(ctrl, tab_id)
	case "btn-open-cover":
		ctrl.cover_open = true
		emit_modal_state(ctrl, tab_id)
	case "btn-close-cover":
		ctrl.cover_open = false
		emit_modal_state(ctrl, tab_id)
	case "btn-dlg-alert":
		id := ctrl.next_dialog_id; ctrl.next_dialog_id += 1
		bridge.mock_host_emit_dialog(&ctrl.engine.host, bridge.Dialog_Request{
			id = id, tab_id = tab_id, kind = .Alert,
			message = "Fyre FIFO Alert Dialog — press OK to acknowledge.",
		})
	case "btn-dlg-confirm":
		id := ctrl.next_dialog_id; ctrl.next_dialog_id += 1
		bridge.mock_host_emit_dialog(&ctrl.engine.host, bridge.Dialog_Request{
			id = id, tab_id = tab_id, kind = .Confirm,
			message = "Confirm unidirectional RenderOp commit?",
		})
	case "btn-dlg-prompt":
		id := ctrl.next_dialog_id; ctrl.next_dialog_id += 1
		bridge.mock_host_emit_dialog(&ctrl.engine.host, bridge.Dialog_Request{
			id = id, tab_id = tab_id, kind = .Prompt,
			message = "Enter a tag name for the prompt test:",
			default_text = "skald-v1.2",
		})

	// /lifecycle overlays & offline simulation
	case "lc-show-connecting":
		bridge.mock_host_simulate_connection_state(&ctrl.engine.host, tab_id, bridge.Connection_State{tag = .Connecting})
		emit_lifecycle_status(ctrl, tab_id, "connecting")
	case "lc-show-disconnected":
		bridge.mock_host_simulate_connection_state(&ctrl.engine.host, tab_id, bridge.Connection_State{tag = .Disconnected, reason = "Simulated network drop"})
		emit_lifecycle_status(ctrl, tab_id, "disconnected")
	case "lc-show-error":
		bridge.mock_host_simulate_connection_state(&ctrl.engine.host, tab_id, bridge.Connection_State{
			tag = .Error,
			failure = bridge.Navigation_Failure{
				tab_id = tab_id,
				url = "https://skald.fyre.local/lifecycle",
				message = "Simulated HTTP 503 upstream failure",
				status_code = i32(503),
			},
		})
		emit_lifecycle_status(ctrl, tab_id, "error")
	case "lc-toggle-offline":
		next_off := !bridge.mock_host_is_simulated_offline(&ctrl.engine.host)
		bridge.mock_host_set_simulated_offline(&ctrl.engine.host, next_off)
		if next_off {
			bridge.mock_host_simulate_connection_state(&ctrl.engine.host, tab_id, bridge.Connection_State{tag = .Disconnected, reason = "Offline mode simulated"})
			emit_lifecycle_status(ctrl, tab_id, "disconnected")
		} else {
			bridge.mock_host_simulate_connection_state(&ctrl.engine.host, tab_id, bridge.Connection_State{tag = .Connected})
			emit_lifecycle_status(ctrl, tab_id, "none")
		}
	case "lc-clear":
		bridge.mock_host_set_simulated_offline(&ctrl.engine.host, false)
		bridge.mock_host_simulate_connection_state(&ctrl.engine.host, tab_id, bridge.Connection_State{tag = .Connected})
		emit_lifecycle_status(ctrl, tab_id, "none")

	// /benchmark 200-op stress burst
	case "btn-bench-burst":
		_ = run_200_op_burst(ctrl, tab_id)
	}
}

@(private = "file")
handle_edit_control :: proc(
	ctrl: ^Showcase_Controller,
	tab_id: bridge.Tab_ID,
	node_id: bridge.Node_ID,
	dom_id: string,
	state: bridge.Control_State,
	edit_revision: u64,
) {
	ctrl.forms.revisions += 1

	// Update server-side mirror state & emit strictly incremental SetControlState echo
	// with matching `acknowledged_edit_revision` (NEVER ResetDocument!).
	switch s in state {
	case bridge.Control_State_Text:
		switch dom_id {
		case "form-name":
			delete(ctrl.forms.name, ctrl.allocator)
			ctrl.forms.name = strings.clone(s.value, ctrl.allocator)
		case "form-secret":
			delete(ctrl.forms.secret, ctrl.allocator)
			ctrl.forms.secret = strings.clone(s.value, ctrl.allocator)
		case "form-search":
			delete(ctrl.forms.search, ctrl.allocator)
			ctrl.forms.search = strings.clone(s.value, ctrl.allocator)
		case "form-time":
			delete(ctrl.forms.time_iso, ctrl.allocator)
			ctrl.forms.time_iso = strings.clone(s.value, ctrl.allocator)
		}
	case bridge.Control_State_Checked:
		switch dom_id {
		case "form-terms":  ctrl.forms.terms = s.value
		case "form-alerts": ctrl.forms.alerts = s.value
		}
	case bridge.Control_State_Selection:
		val := s.values[0] if len(s.values) > 0 else ""
		switch dom_id {
		case "form-tier":
			delete(ctrl.forms.tier, ctrl.allocator)
			ctrl.forms.tier = strings.clone(val, ctrl.allocator)
		case "form-region":
			delete(ctrl.forms.region, ctrl.allocator)
			ctrl.forms.region = strings.clone(val, ctrl.allocator)
		case "form-density":
			delete(ctrl.forms.density, ctrl.allocator)
			ctrl.forms.density = strings.clone(val, ctrl.allocator)
		}
	case bridge.Control_State_Numeric:
		switch dom_id {
		case "form-qty":    ctrl.forms.qty = s.value
		case "form-volume": ctrl.forms.volume = s.value
		case "form-steps":  ctrl.forms.step_idx = s.value
		case "form-rating": ctrl.forms.rating = s.value
		}
	case bridge.Control_State_Date:
		if dom_id == "form-date" {
			delete(ctrl.forms.date_iso, ctrl.allocator)
			ctrl.forms.date_iso = strings.clone(s.iso8601, ctrl.allocator)
		}
	case bridge.Control_State_Color:
		if dom_id == "form-color" {
			delete(ctrl.forms.color_hex, ctrl.allocator)
			ctrl.forms.color_hex = strings.clone(s.css_value, ctrl.allocator)
		}
	case bridge.Control_State_None, bridge.Control_State_Multi_Date:
	}

	ops: [dynamic]bridge.Render_Op
	defer delete(ops)
	append(&ops, bridge.Render_Op_Set_Control_State{
		node_id                    = node_id,
		state                      = state,
		acknowledged_edit_revision = edit_revision,
	})
	summary := fmt.tprintf(`Name: "%s" · Tier: %s · Region: %s · Alerts: %s · Volume: %.0f%% · Revisions: %d`,
		ctrl.forms.name, ctrl.forms.tier, ctrl.forms.region,
		"ON" if ctrl.forms.alerts else "OFF",
		ctrl.forms.volume, ctrl.forms.revisions)
	if op_sum, ok := make_label_op(&ctrl.engine.store, "forms-summary", summary); ok {
		append(&ops, op_sum)
	}
	_ = bridge.mock_host_emit_ops(&ctrl.engine.host, tab_id, ops[:])
}

@(private = "file")
handle_custom_event :: proc(
	ctrl: ^Showcase_Controller,
	tab_id: bridge.Tab_ID,
	node_id: bridge.Node_ID,
	dom_id: string,
	name: string,
	detail_json: Maybe(string),
) {
	// Modal dismiss upward events (`SPEC.md` unidirectional contract — NEVER local close!)
	if name == "dismiss" {
		if dom_id == "nav-sheet" {
			ctrl.sheet_open = false
			emit_modal_state(ctrl, tab_id)
		} else if dom_id == "nav-cover" {
			ctrl.cover_open = false
			emit_modal_state(ctrl, tab_id)
		}
		return
	}

	// Incremental TabView switch (zero document reset!)
	if dom_id == "collections-tabs" && name == "select" {
		idx := 0
		if d, ok := detail_json.?; ok {
			if pos := strings.index(d, ":"); pos >= 0 {
				num_part := strings.trim(d[pos + 1:], " \t\r\n}")
				if parsed, pok := strconv.parse_int(num_part); pok {
					idx = parsed
				}
			}
		}
		ops := [1]bridge.Render_Op{
			bridge.Render_Op_Set_Attribute{
				node_id = node_id,
				name    = "selectedIndex",
				value   = fmt.tprintf("%d", idx),
			},
		}
		_ = bridge.mock_host_emit_ops(&ctrl.engine.host, tab_id, ops[:])
	}
}

// Called after the shell handles a dialog response so `/navigation` echoes the result incrementally.
showcase_record_dialog_response :: proc(ctrl: ^Showcase_Controller, accepted: bool, text: string) {
	delete(ctrl.last_dialog_note, ctrl.allocator)
	if len(text) > 0 {
		ctrl.last_dialog_note = fmt.aprintf("Last dialog response: %s (text=%q)", "Accepted" if accepted else "Dismissed", text, allocator = ctrl.allocator)
	} else {
		ctrl.last_dialog_note = fmt.aprintf("Last dialog response: %s", "Accepted" if accepted else "Dismissed", allocator = ctrl.allocator)
	}
	if ctrl.current_route == "/navigation" {
		emit_single_label(ctrl, ctrl.engine.active_tab, "nav-dialog-status", ctrl.last_dialog_note)
	}
}

// ============================================================================
// Deterministic Monospace Syntax Tokenizer for 3-Tab Source Inspector
// ============================================================================

tokenize_source_line :: proc(line: string, is_vml: bool, allocator := context.temp_allocator) -> []Syntax_Token {
	tokens := make([dynamic]Syntax_Token, 0, 8, allocator)
	n := len(line)
	if n == 0 { return tokens[:] }

	trimmed := strings.trim_space(line)
	if (!is_vml && (strings.has_prefix(trimmed, "/*") || strings.has_prefix(trimmed, "*") || strings.has_prefix(trimmed, "//"))) ||
	   (is_vml && strings.has_prefix(trimmed, "<!--")) {
		append(&tokens, Syntax_Token{text = line, kind = .Comment})
		return tokens[:]
	}

	i := 0
	for i < n {
		c := line[i]
		if c == '"' {
			start := i
			i += 1
			for i < n && line[i] != '"' { i += 1 }
			if i < n { i += 1 }
			append(&tokens, Syntax_Token{text = line[start:i], kind = .String_Val})
			continue
		}
		if is_vml && c == '<' {
			start := i
			i += 1
			if i < n && (line[i] == '/' || line[i] == '!') { i += 1 }
			for i < n && line[i] != ' ' && line[i] != '>' && line[i] != '/' { i += 1 }
			append(&tokens, Syntax_Token{text = line[start:i], kind = .Tag_Or_At})
			continue
		}
		if !is_vml && c == '@' {
			start := i
			i += 1
			for i < n && ((line[i] >= 'a' && line[i] <= 'z') || (line[i] >= 'A' && line[i] <= 'Z') || line[i] == '-') { i += 1 }
			append(&tokens, Syntax_Token{text = line[start:i], kind = .Tag_Or_At})
			continue
		}
		if !is_vml && c == '#' && i + 1 < n && is_hex_byte(line[i + 1]) {
			start := i
			i += 1
			for i < n && is_hex_byte(line[i]) { i += 1 }
			append(&tokens, Syntax_Token{text = line[start:i], kind = .Number_Or_Color})
			continue
		}
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '-' || c == '_' {
			start := i
			for i < n && ((line[i] >= 'a' && line[i] <= 'z') || (line[i] >= 'A' && line[i] <= 'Z') || (line[i] >= '0' && line[i] <= '9') || line[i] == '-' || line[i] == '_') {
				i += 1
			}
			word := line[start:i]
			kind := Syntax_Token_Kind.Plain
			if is_vml && i < n && line[i] == '=' {
				kind = .Attr_Or_Prop
			} else if !is_vml && (strings.has_prefix(word, "--") || (i < n && (line[i] == '(' || line[i] == ':'))) {
				kind = .Attr_Or_Prop
			}
			append(&tokens, Syntax_Token{text = word, kind = kind})
			continue
		}
		if c >= '0' && c <= '9' {
			start := i
			for i < n && ((line[i] >= '0' && line[i] <= '9') || line[i] == '.') { i += 1 }
			append(&tokens, Syntax_Token{text = line[start:i], kind = .Number_Or_Color})
			continue
		}
		start := i
		i += 1
		kind := Syntax_Token_Kind.Punctuation if (c == '>' || c == '/' || c == '{' || c == '}' || c == '(' || c == ')' || c == ';' || c == ':' || c == '=') else Syntax_Token_Kind.Plain
		append(&tokens, Syntax_Token{text = line[start:i], kind = kind})
	}
	return tokens[:]
}

@(private = "file")
is_hex_byte :: proc(b: u8) -> bool {
	return (b >= '0' && b <= '9') || (b >= 'a' && b <= 'f') || (b >= 'A' && b <= 'F')
}

@(private = "file")
write_json_escaped :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for i in 0 ..< len(s) {
		c := s[i]
		switch c {
		case '"':  strings.write_string(b, `\"`)
		case '\\': strings.write_string(b, `\\`)
		case '\n': strings.write_string(b, `\n`)
		case '\r': strings.write_string(b, `\r`)
		case '\t': strings.write_string(b, `\t`)
		case:
			if c >= 0x20 { strings.write_byte(b, c) }
		}
	}
	strings.write_byte(b, '"')
}

// ============================================================================
// Headless `--check` Sweep & `--bench` Harness
// ============================================================================

showcase_run_check :: proc() -> bool {
	ctrl: Showcase_Controller
	if !showcase_controller_init(&ctrl, "/counter", true, false, false) {
		fmt.eprintln("[check] FAIL: Showcase_Controller init failed")
		return false
	}
	defer showcase_controller_destroy(&ctrl)

	// Verify DialectManifest query
	manifest, mst := bridge.mock_host_query_dialect_manifest(&ctrl.engine.host)
	defer bridge.dialect_manifest_destroy(&manifest)
	if mst != .OK || manifest.dialect != "skald" || len(manifest.elements) < 60 {
		fmt.eprintln("[check] FAIL: DialectManifest verification failed")
		return false
	}

	// Sweep all 16 canonical routes
	for r in SHOWCASE_ROUTES {
		fyre.diagnostics_clear_events(&ctrl.engine.diagnostics)
		fyre.diagnostics_reset_deduplication(&ctrl.engine.diagnostics)
		if !showcase_navigate(&ctrl, r.path) {
			fmt.eprintf("[check] FAIL: navigate(%s) returned false\n", r.path)
			return false
		}
		if bridge.node_store_count(&ctrl.engine.store) == 0 {
			fmt.eprintf("[check] FAIL: route %s produced empty NodeStore\n", r.path)
			return false
		}
		if r.path != "/resiliency" {
			if fyre.diagnostics_count(&ctrl.engine.diagnostics) > 0 {
				fmt.eprintf("[check] FAIL: unexpected diagnostic on clean route %s (count=%d)\n",
					r.path, fyre.diagnostics_count(&ctrl.engine.diagnostics))
				return false
			}
		}
	}

	// Verify live Accept header on /desktop-native
	_ = showcase_navigate(&ctrl, "/desktop-native")
	if !strings.contains(ctrl.last_accept, "text/skald+vml") || strings.contains(ctrl.last_accept, "color-scheme=system") {
		fmt.eprintf("[check] FAIL: invalid Accept header: %s\n", ctrl.last_accept)
		return false
	}

	// Verify live clipboard copy of active Source Inspector tab
	if !showcase_copy_active_source(&ctrl) {
		fmt.eprintln("[check] FAIL: Source Inspector clipboard copy failed")
		return false
	}

	// Verify 200-op incremental burst on /benchmark with ZERO full resets
	_ = showcase_navigate(&ctrl, "/benchmark")
	resets_before := ctrl.engine.full_reset_commits
	_ = run_200_op_burst(&ctrl, ctrl.engine.active_tab)
	if ctrl.engine.full_reset_commits != resets_before {
		fmt.eprintln("[check] FAIL: 200-op burst triggered unexpected full document reset")
		return false
	}

	fmt.printf("[check] PASS: 16/16 routes healthy | dialect=%s | elements=%d | modifiers=%d | capabilities=%d\n",
		manifest.dialect, len(manifest.elements), len(manifest.modifiers), len(manifest.capability_ids))
	return true
}

showcase_run_benchmark :: proc() -> bool {
	ctrl: Showcase_Controller
	if !showcase_controller_init(&ctrl, "/benchmark", true, false, false) {
		fmt.eprintln("[bench] FAIL: Showcase_Controller init failed")
		return false
	}
	defer showcase_controller_destroy(&ctrl)

	// 1. Measure 16-route full VML + VSS navigation sweep
	t_nav := time.now()
	for _ in 0 ..< 5 {
		for r in SHOWCASE_ROUTES {
			_ = showcase_navigate(&ctrl, r.path)
		}
	}
	nav_ms := time.duration_milliseconds(time.since(t_nav))

	// 2. Measure 20x 200-op incremental RenderOp bursts (4,000 live RenderOps)
	_ = showcase_navigate(&ctrl, "/benchmark")
	resets_before := ctrl.engine.full_reset_commits
	t_ops := time.now()
	for _ in 0 ..< 20 {
		_ = run_200_op_burst(&ctrl, ctrl.engine.active_tab)
	}
	ops_ms := time.duration_milliseconds(time.since(t_ops))
	total_ops := 20 * 200
	us_per_op := (ops_ms * 1000.0) / f64(total_ops)

	if ctrl.engine.full_reset_commits != resets_before {
		fmt.eprintln("[bench] FAIL: incremental burst unexpectedly triggered ResetDocument")
		return false
	}

	fmt.printf("[bench] 80 full VML+VSS route loads: %.2f ms (%.3f ms/route)\n", nav_ms, nav_ms / 80.0)
	fmt.printf("[bench] %d incremental RenderOps (20x200 burst): %.2f ms (%.2f us/op, 0 full resets)\n",
		total_ops, ops_ms, us_per_op)
	return true
}
