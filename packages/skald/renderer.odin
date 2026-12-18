package fyre_skald

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import bridge "fyre:bridge"
import sk "gui:skald"

MAX_RENDER_DEPTH :: 256
MAX_TABLE_COLS   :: 16

// Internal local sub-message for `sk.map_msg_for` per-node widgets (`dialog`, `collapsible`, `tabs`, `toast`, `chip`, `breadcrumb`, `tree`, `accordion`).
@(private = "file")
Node_Local_Msg :: union {
	Local_Dismiss,
	Local_Toggle,
	Local_Int_Select,
	Local_Str_Close,
}
@(private = "file") Local_Dismiss    :: struct{}
@(private = "file") Local_Toggle     :: distinct bool
@(private = "file") Local_Int_Select :: distinct int
@(private = "file") Local_Str_Close  :: distinct string

@(private = "file")
wrap_local_dismiss :: proc(nid: bridge.Node_ID, m: Node_Local_Msg) -> Fyre_Skald_Msg {
	_ = m
	return Fyre_Msg_Custom_Event{node_id = nid, name = "dismiss"}
}

@(private = "file")
wrap_local_toggle :: proc(nid: bridge.Node_ID, m: Node_Local_Msg) -> Fyre_Skald_Msg {
	if b, ok := m.(Local_Toggle); ok {
		return Fyre_Msg_Custom_Event{
			node_id     = nid,
			name        = "toggle",
			detail_json = `{"open":true}` if bool(b) else `{"open":false}`,
		}
	}
	return Fyre_Msg_Noop{}
}

@(private = "file")
wrap_local_tab :: proc(nid: bridge.Node_ID, m: Node_Local_Msg) -> Fyre_Skald_Msg {
	if idx, ok := m.(Local_Int_Select); ok {
		return Fyre_Msg_Custom_Event{
			node_id     = nid,
			name        = "change",
			detail_json = fmt.tprintf(`{{"index":%d}}`, int(idx)),
		}
	}
	return Fyre_Msg_Noop{}
}

@(private = "file")
wrap_local_select :: proc(nid: bridge.Node_ID, m: Node_Local_Msg) -> Fyre_Skald_Msg {
	if idx, ok := m.(Local_Int_Select); ok {
		return Fyre_Msg_Custom_Event{
			node_id     = nid,
			name        = "select",
			detail_json = fmt.tprintf(`{{"index":%d}}`, int(idx)),
		}
	}
	return Fyre_Msg_Noop{}
}

@(private = "file")
wrap_local_chip_close :: proc(nid: bridge.Node_ID, m: Node_Local_Msg) -> Fyre_Skald_Msg {
	if lbl, ok := m.(Local_Str_Close); ok {
		b := strings.builder_make(0, 64, context.temp_allocator)
		strings.write_string(&b, `{"label":`)
		bridge.write_json_escaped_string(&b, string(lbl))
		strings.write_byte(&b, '}')
		return Fyre_Msg_Custom_Event{node_id = nid, name = "dismiss", detail_json = strings.to_string(b)}
	}
	return Fyre_Msg_Noop{}
}

// Payload callbacks for Skald's native value-emitting widgets (zero closures!)
@(private = "file")
cb_text_edit :: proc(nid: bridge.Node_ID, new_val: string) -> Fyre_Skald_Msg {
	u16_len := bridge.utf8_to_utf16_len(new_val)
	return Fyre_Msg_Text_Edit{node_id = nid, new_value = new_val, sel_start = u16_len, sel_end = u16_len}
}

@(private = "file")
cb_bool_edit :: proc(nid: bridge.Node_ID, new_val: bool) -> Fyre_Skald_Msg {
	return Fyre_Msg_Bool_Edit{node_id = nid, new_value = new_val}
}

@(private = "file")
cb_select_edit :: proc(nid: bridge.Node_ID, new_val: string) -> Fyre_Skald_Msg {
	return Fyre_Msg_Selection_Edit{node_id = nid, new_value = new_val}
}

@(private = "file")
cb_slider_edit :: proc(nid: bridge.Node_ID, new_val: f32) -> Fyre_Skald_Msg {
	return Fyre_Msg_Numeric_Edit{node_id = nid, new_value = f64(new_val)}
}

@(private = "file")
cb_number_edit :: proc(nid: bridge.Node_ID, new_val: f64) -> Fyre_Skald_Msg {
	return Fyre_Msg_Numeric_Edit{node_id = nid, new_value = new_val}
}

@(private = "file")
cb_rating_edit :: proc(nid: bridge.Node_ID, v: int) -> Fyre_Skald_Msg {
	return Fyre_Msg_Numeric_Edit{node_id = nid, new_value = f64(v)}
}

@(private = "file")
cb_date_edit :: proc(nid: bridge.Node_ID, d: sk.Date) -> Fyre_Skald_Msg {
	iso := fmt.tprintf("%04d-%02d-%02d", d.year, d.month, d.day)
	return Fyre_Msg_Date_Edit{node_id = nid, iso8601 = iso}
}

@(private = "file")
cb_time_edit :: proc(nid: bridge.Node_ID, tm: sk.Time) -> Fyre_Skald_Msg {
	iso := fmt.tprintf("%02d:%02d", tm.hour, tm.minute)
	return Fyre_Msg_Text_Edit{node_id = nid, new_value = iso, sel_start = 5, sel_end = 5}
}

@(private = "file")
cb_color_edit :: proc(nid: bridge.Node_ID, col: sk.Color) -> Fyre_Skald_Msg {
	hex := fmt.tprintf("#%s", sk.color_to_hex(col))
	return Fyre_Msg_Color_Edit{node_id = nid, css_value = hex}
}

@(private = "file")
Radio_Payload :: struct {
	node_id: bridge.Node_ID,
	options: []string,
}

@(private = "file")
cb_radio_or_seg_edit :: proc(p: Radio_Payload, index: int) -> Fyre_Skald_Msg {
	val := p.options[index] if index >= 0 && index < len(p.options) else fmt.tprintf("%d", index)
	return Fyre_Msg_Selection_Edit{node_id = p.node_id, new_value = val}
}

// Track approximate layout cursor during view build so `Geometry_Snapshot` ALWAYS has
// real non-zero layout bounds (`width > 0 && height > 0`) in BOTH GPU and headless frames!
Render_Pass :: struct {
	engine:       ^Fyre_Engine,
	store:        ^bridge.Fyre_Node_Store,
	ctx:          ^sk.Ctx(Fyre_Skald_Msg),
	avail_w:      f32,
	avail_h:      f32,
	cursor_y:     f32,
	z_counter:    i64,
	is_lifecycle: bool,
	lifecycle_err_msg:  string,
	lifecycle_status:   string,
	lifecycle_fail_url: string,
}

// Primary entry point: renders the engine's current `Fyre_Node_Store` (plus any active
// canonical-origin `<head>` lifecycle template overlay/replacement and FIFO dialog) into a `sk.View`.
engine_render_document :: proc(
	e: ^Fyre_Engine,
	ctx: ^sk.Ctx(Fyre_Skald_Msg),
	avail_w: f32,
	avail_h: f32,
	dt: f32 = 0.016,
) -> sk.View {
	e.frame_count += 1
	// Flush deferred GPU image evictions cleanly before emitting views
	if ctx.renderer != nil {
		image_registry_flush_evictions(&e.images, ctx.renderer)
	}

	// Step active analytic springs (`prefers-reduced-motion` snaps immediately)
	for nid, &sp in e.node_springs {
		_ = spring_step(&sp.width_spring, dt, e.reduced_motion)
		_ = spring_step(&sp.height_spring, dt, e.reduced_motion)
		_ = nid
	}

	// Check if a lifecycle state (`launch`, `connecting`, `disconnected`, `error`) is active (`SPEC.md` §9.3)
	lc_tag := e.lifecycle.active_state.tag
	if lc_tag != .Connected {
		lc_kind := bridge.Lifecycle_Kind.Launch
		switch lc_tag {
		case .Launch:       lc_kind = .Launch
		case .Connecting:   lc_kind = .Connecting
		case .Disconnected: lc_kind = .Disconnected
		case .Error:        lc_kind = .Error
		case .Connected:
		}
		rec, _, ok := lifecycle_manager_resolve(&e.lifecycle, e.lifecycle.active_origin, lc_kind, &e.diagnostics, context.temp_allocator)
		if ok && len(rec.vml) > 0 {
			lc_view := render_lifecycle_vml_template(e, ctx, rec.vml, avail_w, avail_h)
			// `.Replace` replaces the document; `.Overlay` / `.Automatic` renders over the live body if present!
			if rec.presentation == .Replace || e.store.root_id == nil {
				return sk.col(lc_view, padding = 16, width = avail_w, cross_align = .Stretch)
			}
			body_view := render_live_store_view(e, ctx, avail_w, avail_h)
			return sk.col(lc_view, body_view, spacing = 12, width = avail_w, cross_align = .Stretch)
		}
	}

	doc_view := render_live_store_view(e, ctx, avail_w, avail_h)

	// Render front FIFO native dialog (`alert` / `confirm` / `prompt`) if queued (`SPEC.md` §9.1)
	if front_dlg, has_dlg := nav_coordinator_front_dialog(&e.navigation); has_dlg {
		dlg_banner := build_fifo_dialog_overlay(ctx, front_dlg^)
		return sk.col(dlg_banner, doc_view, spacing = 12, width = avail_w, cross_align = .Stretch)
	}

	return doc_view
}

@(private = "file")
render_live_store_view :: proc(e: ^Fyre_Engine, ctx: ^sk.Ctx(Fyre_Skald_Msg), avail_w, avail_h: f32) -> sk.View {
	root_id, has_root := e.store.root_id.?
	if !has_root {
		return sk.empty_state(ctx, "No Document Loaded", "Waiting for VML RenderCommit from Crane host.")
	}
	pass := Render_Pass{
		engine  = e,
		store   = &e.store,
		ctx     = ctx,
		avail_w = max(avail_w, 320),
		avail_h = max(avail_h, 240),
	}
	return render_node(&pass, root_id, 0)
}

// Parse & render a real `<head>` lifecycle VML template through the exact same Fyre VML/VSS renderer (`SPEC.md` §9.3)!
@(private = "file")
render_lifecycle_vml_template :: proc(e: ^Fyre_Engine, ctx: ^sk.Ctx(Fyre_Skald_Msg), vml: string, avail_w, avail_h: f32) -> sk.View {
	next_id: bridge.Node_ID = 900_000
	parsed_root, err_msg, ok := bridge.vml_parse_raw(vml, &next_id, context.temp_allocator)
	_ = err_msg
	if !ok {
		return sk.alert(ctx, "Lifecycle Template Parse Error", "Could not parse lifecycle VML template.", tone = .Danger)
	}

	tmp_store: bridge.Fyre_Node_Store
	bridge.node_store_init(&tmp_store, context.temp_allocator)
	ops := [1]bridge.Render_Op{bridge.Render_Op_Reset_Document{root = parsed_root}}
	commit := bridge.Render_Commit{tab_id = e.active_tab, sequence = 1, ops = ops[:]}
	_ = bridge.node_store_apply_commit(&tmp_store, &commit)

	err_text := "Connection interrupted"
	status_text := "Status: --"
	fail_url := e.navigation.current_url
	if r, has_r := e.lifecycle.active_state.reason.?; has_r && len(r) > 0 {
		err_text = r
	}
	if f, has_f := e.lifecycle.active_state.failure.?; has_f {
		if len(f.message) > 0 { err_text = f.message }
		if sc, has_sc := f.status_code.?; has_sc {
			status_text = fmt.tprintf("HTTP %d", sc)
		}
		if len(f.url) > 0 { fail_url = f.url }
	}

	pass := Render_Pass{
		engine             = e,
		store              = &tmp_store,
		ctx                = ctx,
		avail_w            = max(avail_w, 320),
		avail_h            = max(avail_h, 240),
		is_lifecycle       = true,
		lifecycle_err_msg  = err_text,
		lifecycle_status   = status_text,
		lifecycle_fail_url = fail_url,
	}
	rid, has_rid := tmp_store.root_id.?
	if !has_rid { return sk.spacer(0) }
	return render_node(&pass, rid, 0)
}

@(private = "file")
build_fifo_dialog_overlay :: proc(ctx: ^sk.Ctx(Fyre_Skald_Msg), req: bridge.Dialog_Request) -> sk.View {
	th := ctx.theme
	title := "Alert"
	switch req.kind {
	case .Alert:   title = "Alert Dialog"
	case .Confirm: title = "Confirm Action"
	case .Prompt:  title = "Prompt Input"
	}

	btns := make([dynamic]sk.View, 0, 2, context.temp_allocator)
	append(&btns, sk.button(
		ctx,
		"OK",
		Fyre_Msg_Dialog_Response{request_id = req.id, accepted = true, text = req.default_text},
		id = sk.Widget_ID(990_000 + req.id * 2),
		bg = th.color.primary,
		fg = th.color.on_primary,
		radius = th.radius.sm,
		padding = {14, 7},
	))
	if req.kind == .Confirm || req.kind == .Prompt {
		append(&btns, sk.button(
			ctx,
			"Cancel",
			Fyre_Msg_Dialog_Response{request_id = req.id, accepted = false},
			id = sk.Widget_ID(990_000 + req.id * 2 + 1),
			bg = th.color.elevated,
			fg = th.color.fg,
			radius = th.radius.sm,
			padding = {14, 7},
		))
	}

	return sk.col(
		sk.text(title, th.color.fg, th.font.size_lg),
		sk.text(req.message, th.color.fg_muted, th.font.size_md, max_width = 520),
		sk.row(..btns[:], spacing = 8),
		spacing = 10,
		padding = 16,
		bg = th.color.elevated,
		radius = th.radius.md,
		shadow = 8,
		cross_align = .Start,
	)
}

@(private = "file")
element_modifier_context :: proc(tag: string) -> Modifier_Context {
	switch tag {
	case "Text", "Title", "RichText", "SelectableText", "Label", "CodeBlock":
		return .Text
	case "Rectangle", "RoundedRectangle", "Circle", "Capsule", "Canvas":
		return .Shape
	case "Image", "AsyncImage", "Svg":
		return .Image
	}
	return .View
}

@(private = "file")
record_node_geometry :: proc(pass: ^Render_Pass, node_id: bridge.Node_ID, est_w, est_h: f32, rendered_text := "") {
	if pass.is_lifecycle { return }
	pass.z_counter += 1
	w := max(est_w, 24)
	h := max(est_h, 24)
	if pass.ctx != nil && pass.ctx.widgets != nil {
		// If Skald computed an exact screen rect last frame, prefer it!
		if wid, ok := pass.engine.rendered_widgets_ids[node_id]; ok && wid != 0 {
			if st, has_st := pass.ctx.widgets.states[sk.Widget_ID(wid)]; has_st && st.last_rect.w > 0 && st.last_rect.h > 0 {
				bridge.geometry_update_node(
					&pass.engine.geometry,
					node_id,
					bridge.C_Rect{x = f64(st.last_rect.x), y = f64(st.last_rect.y), width = f64(st.last_rect.w), height = f64(st.last_rect.h)},
					true,
					pass.z_counter,
					false, {},
					len(rendered_text) > 0, rendered_text,
				)
				return
			}
		}
	}
	bridge.geometry_update_node(
		&pass.engine.geometry,
		node_id,
		bridge.C_Rect{x = 16, y = f64(pass.cursor_y), width = f64(w), height = f64(h)},
		true,
		pass.z_counter,
		false, {},
		len(rendered_text) > 0, rendered_text,
	)
	pass.cursor_y += min(h, 48) + 4
}

@(private = "file")
collect_text_content :: proc(store: ^bridge.Fyre_Node_Store, node: ^bridge.Fyre_Node, allocator := context.temp_allocator) -> string {
	if node == nil { return "" }
	if v, ok := bridge.fyre_node_attr(node, "value"); ok && len(v) > 0 {
		return v
	}
	if len(node.text) > 0 {
		return node.text
	}
	if len(node.child_ids) == 0 { return "" }
	b := strings.builder_make(0, 64, allocator)
	for cid in node.child_ids {
		if ch, ok := bridge.node_store_get(store, cid); ok {
			if ch.kind == .Text {
				strings.write_string(&b, ch.text)
			} else if ch.tag == "Text" {
				strings.write_string(&b, collect_text_content(store, ch, allocator))
			}
		}
	}
	return strings.trim_space(strings.to_string(b))
}

@(private = "file")
parse_node_f32_attr :: proc(pass: ^Render_Pass, node: ^bridge.Fyre_Node, name: string, fallback: f32, non_negative := false) -> f32 {
	raw, has := bridge.fyre_node_attr(node, name)
	if !has { return fallback }
	v, ok := bridge.parse_safe_f64(raw)
	if !ok || (non_negative && v < 0) {
		diagnostics_emit(&pass.engine.diagnostics, bridge.DIAG_ATTR_SANITIZED, .Warning, "attribute",
			fmt.tprintf("Invalid numeric attribute %s='%s'; substituting safe default.", name, raw),
			fmt.tprintf("<%s#%d>", node.tag, node.id))
		return fallback
	}
	return f32(v)
}

@(private = "file")
parse_node_bool_attr :: proc(node: ^bridge.Fyre_Node, name: string, default_val := false, explicit := false, pass: ^Render_Pass = nil) -> bool {
	raw, has := bridge.fyre_node_attr(node, name)
	if !has { return default_val }
	if explicit {
		v, ok := bridge.parse_explicit_bool(raw)
		if !ok {
			if pass != nil {
				diagnostics_emit(&pass.engine.diagnostics, bridge.DIAG_ATTR_SANITIZED, .Warning, "attribute",
					fmt.tprintf("Invalid boolean attribute %s='%s'; expected true|false|1|0.", name, raw),
					fmt.tprintf("<%s#%d>", node.tag, node.id))
			}
			return default_val
		}
		return v
	}
	return bridge.parse_presence_bool(raw)
}

@(private = "file")
is_node_disabled :: proc(node: ^bridge.Fyre_Node, style: ^Resolved_Style) -> bool {
	if style.disabled { return true }
	if (node.interaction_states & bridge.INTERACTION_DISABLED) != 0 { return true }
	return parse_node_bool_attr(node, "disabled", false)
}

@(private = "file")
parse_csv_options :: proc(raw: string, allocator := context.temp_allocator) -> []string {
	if len(strings.trim_space(raw)) == 0 { return nil }
	parts := strings.split(raw, ",", allocator)
	out := make([dynamic]string, 0, len(parts), allocator)
	for p in parts {
		t := strings.trim_space(p)
		if len(t) > 0 { append(&out, t) }
	}
	return out[:]
}

@(private = "file")
tone_from_attr :: proc(raw: string) -> sk.Badge_Tone {
	switch strings.to_lower(strings.trim_space(raw), context.temp_allocator) {
	case "primary", "info", "brand": return .Primary
	case "success", "emerald":       return .Success
	case "warning", "amber":         return .Warning
	case "danger", "error", "red":   return .Danger
	}
	return .Neutral
}

@(private = "file")
render_children_slice :: proc(pass: ^Render_Pass, node: ^bridge.Fyre_Node, depth: int) -> []sk.View {
	out := make([dynamic]sk.View, 0, len(node.child_ids), context.temp_allocator)
	for cid in node.child_ids {
		child, ok := bridge.node_store_get(pass.store, cid)
		if !ok { continue }
		if child.kind == .Comment || child.kind == .Document_Type { continue }
		if child.kind == .Text && len(strings.trim_space(child.text)) == 0 { continue }
		// Skip named slot `<Template name="...">` children from normal flow
		if child.kind == .Element && (child.tag == "Template" || child.kind == .Template) { continue }
		append(&out, render_node(pass, cid, depth + 1))
	}
	return out[:]
}

@(private = "file")
find_template_slot_child :: proc(store: ^bridge.Fyre_Node_Store, parent: ^bridge.Fyre_Node, slot_name: string) -> (bridge.Node_ID, bool) {
	for cid in parent.child_ids {
		ch, ok := bridge.node_store_get(store, cid)
		if !ok { continue }
		if ch.tag == "Template" || ch.kind == .Template {
			if name, hn := bridge.fyre_node_attr(ch, "name"); hn && name == slot_name {
				return cid, true
			}
			if sl, hs := bridge.fyre_node_attr(ch, "slot"); hs && sl == slot_name {
				return cid, true
			}
		}
		if sl, hs := bridge.fyre_node_attr(ch, "slot"); hs && sl == slot_name {
			return cid, true
		}
	}
	return 0, false
}

@(private = "file")
render_node :: proc(pass: ^Render_Pass, node_id: bridge.Node_ID, depth: int) -> sk.View {
	if depth > MAX_RENDER_DEPTH {
		diagnostics_emit(&pass.engine.diagnostics, bridge.DIAG_VIEW_CONSTRAINT, .Warning, "view",
			"Maximum render nesting depth reached; flattening subtree.", fmt.tprintf("<node#%d>", node_id))
		return sk.spacer(0)
	}
	node, ok := bridge.node_store_get(pass.store, node_id)
	if !ok { return sk.spacer(0) }

	ctx := pass.ctx
	th  := ctx.theme

	switch node.kind {
	case .Document, .Document_Fragment:
		kids := render_children_slice(pass, node, depth)
		if len(kids) == 0 { return sk.spacer(0) }
		if len(kids) == 1 { return kids[0] }
		return sk.col(..kids, spacing = 12, width = pass.avail_w, cross_align = .Stretch)
	case .Text:
		txt := strings.trim_space(node.text)
		if len(txt) == 0 { return sk.spacer(0) }
		record_node_geometry(pass, node.id, min(pass.avail_w - 32, f32(len(txt)) * 8), 22, txt)
		return sk.text(txt, th.color.fg, th.font.size_md, max_width = max(pass.avail_w - 48, 200))
	case .Comment, .Document_Type:
		return sk.spacer(0)
	case .Template:
		kids := render_children_slice(pass, node, depth)
		if len(kids) == 0 { return sk.spacer(0) }
		if len(kids) == 1 { return kids[0] }
		return sk.col(..kids, spacing = 8, cross_align = .Stretch)
	case .Element:
	}

	// Register stable native widget ID (`Widget_ID(node.id)`) so incremental commits preserve widget identity!
	wid := sk.Widget_ID(node.id)
	if !pass.is_lifecycle {
		pass.engine.rendered_widgets_ids[node.id] = u64(wid)
	}

	// Lookup tag in boot-frozen `Element_Registry` (`FYRE-TAG-001` / `FYRE-TAG-002`)
	reg_el, found, typo_hint := element_registry_lookup(&pass.engine.registry, node.tag)
	if !found {
		if len(typo_hint) > 0 {
			diagnostics_emit(&pass.engine.diagnostics, bridge.DIAG_TAG_TYPO, .Warning, "tag",
				fmt.tprintf("Unknown tag <%s>. Did you mean <%s>?", node.tag, typo_hint),
				fmt.tprintf("<%s#%d>", node.tag, node.id),
				fmt.tprintf("Did you mean <%s>?", typo_hint))
		} else {
			diagnostics_emit(&pass.engine.diagnostics, bridge.DIAG_TAG_UNKNOWN, .Warning, "tag",
				fmt.tprintf("Unregistered element <%s>; rendering children transparently.", node.tag),
				fmt.tprintf("<%s#%d>", node.tag, node.id))
		}
		// Render child elements transparently inside neutral group without applying parent modifiers
		kids := render_children_slice(pass, node, depth)
		if len(kids) == 0 { return sk.spacer(0) }
		return sk.col(..kids, spacing = 8, cross_align = .Stretch)
	}

	// Resolve VSS 1.1 + inline styles (`FYRE-MOD-001..004`)
	style := resolve_node_style(&pass.engine.modifiers, node, element_modifier_context(node.tag), th, &pass.engine.diagnostics)
	if style.hidden { return sk.spacer(0) }

	// Fault-isolated custom element builder (`FYRE-VIEW-001`)
	if !reg_el.is_builtin && reg_el.custom_cb != nil {
		v, fault_msg, cok := reg_el.custom_cb(reg_el.custom_user, node, &style, ctx)
		if !cok {
			diagnostics_emit(&pass.engine.diagnostics, bridge.DIAG_VIEW_FAULT, .Error, "view",
				fmt.tprintf("Custom view <%s> faulted and was isolated: %s", node.tag, fault_msg),
				fmt.tprintf("<%s#%d>", node.tag, node.id))
			return sk.alert(ctx, fmt.tprintf("Isolated View Fault (<%s>)", node.tag), fault_msg, tone = .Warning)
		}
		record_node_geometry(pass, node.id, style.width if style.has_width else 240, style.height if style.has_height else 44)
		return v
	}

	return render_builtin_element(pass, node, &style, wid, depth)
}

@(private = "file")
render_builtin_element :: proc(
	pass: ^Render_Pass,
	node: ^bridge.Fyre_Node,
	style: ^Resolved_Style,
	wid: sk.Widget_ID,
	depth: int,
) -> sk.View {
	ctx := pass.ctx
	th  := ctx.theme
	disabled := is_node_disabled(node, style)

	// ---- Layout & Containers ------------------------------------------------
	switch node.tag {
	case "Col", "VStack", "Form", "Group", "NavigationStack":
		sp := style.spacing if style.has_spacing else parse_node_f32_attr(pass, node, "spacing", 10, true)
		pad := style.padding if style.has_padding else parse_node_f32_attr(pass, node, "padding", 0, true)
		w := style.width if style.has_width else parse_node_f32_attr(pass, node, "width", 0, true)
		h := style.height if style.has_height else parse_node_f32_attr(pass, node, "height", 0, true)
		if style.width_full && w == 0 { w = pass.avail_w }
		bg := style.bg if style.has_bg else sk.Color{}
		rad := style.radius if style.has_radius else (th.radius.md if style.has_bg else 0)
		ca := style.cross_align if style.has_cross_align else sk.Cross_Align.Stretch
		ma := style.main_align if style.has_main_align else sk.Main_Align.Start
		sh := f32(style.shadow_level * 4) if style.has_shadow else 0

		// Analytic spring animation hook when `animateSize="true"` or `.animation()` is set
		if style.animated || parse_node_bool_attr(node, "animateSize", false) {
			target_w := w if w > 0 else 240
			target_h := h if h > 0 else 54
			if sp_st, exists := &pass.engine.node_springs[node.id]; exists && sp_st.initialized {
				spring_set_target(&sp_st.width_spring, target_w, pass.engine.reduced_motion)
				spring_set_target(&sp_st.height_spring, target_h, pass.engine.reduced_motion)
				w = sp_st.width_spring.value
				h = sp_st.height_spring.value
			} else {
				pass.engine.node_springs[node.id] = Node_Anim_State{
					width_spring  = spring_init(target_w),
					height_spring = spring_init(target_h),
					initialized   = true,
				}
			}
		}

		prev_avail := pass.avail_w
		inner_avail := (w if w > 0 else prev_avail) - pad * 2
		if inner_avail > 120 { pass.avail_w = inner_avail }
		kids := render_children_slice(pass, node, depth)
		pass.avail_w = prev_avail
		record_node_geometry(pass, node.id, w if w > 0 else pass.avail_w, h if h > 0 else f32(max(len(kids), 1)) * 36)
		inner := sk.col(..kids, spacing = sp, padding = pad, width = w, height = h, main_align = ma, cross_align = ca, bg = bg, radius = rad, shadow = sh)
		return wrap_border_if_needed(inner, style, th)

	case "Row", "HStack":
		sp := style.spacing if style.has_spacing else parse_node_f32_attr(pass, node, "spacing", 10, true)
		pad := style.padding if style.has_padding else parse_node_f32_attr(pass, node, "padding", 0, true)
		w := style.width if style.has_width else parse_node_f32_attr(pass, node, "width", 0, true)
		h := style.height if style.has_height else parse_node_f32_attr(pass, node, "height", 0, true)
		bg := style.bg if style.has_bg else sk.Color{}
		rad := style.radius if style.has_radius else (th.radius.md if style.has_bg else 0)
		ca := style.cross_align if style.has_cross_align else sk.Cross_Align.Center
		ma := style.main_align if style.has_main_align else sk.Main_Align.Start
		kids := render_children_slice(pass, node, depth)
		record_node_geometry(pass, node.id, w if w > 0 else pass.avail_w, h if h > 0 else 40)
		inner := sk.row(..kids, spacing = sp, padding = pad, width = w, height = h, main_align = ma, cross_align = ca, bg = bg, radius = rad)
		return wrap_border_if_needed(inner, style, th)

	case "WrapRow":
		sp := style.spacing if style.has_spacing else parse_node_f32_attr(pass, node, "spacing", 8, true)
		lsp := parse_node_f32_attr(pass, node, "lineSpacing", sp, true)
		pad := style.padding if style.has_padding else parse_node_f32_attr(pass, node, "padding", 0, true)
		w := style.width if style.has_width else parse_node_f32_attr(pass, node, "width", 0, true)
		bg := style.bg if style.has_bg else sk.Color{}
		rad := style.radius if style.has_radius else 0
		kids := render_children_slice(pass, node, depth)
		record_node_geometry(pass, node.id, w if w > 0 else pass.avail_w, 44)
		return sk.wrap_row(..kids, spacing = sp, line_spacing = lsp, padding = pad, width = w, bg = bg, radius = rad)

	case "ZStack":
		pad := style.padding if style.has_padding else 8
		bg := style.bg if style.has_bg else th.color.surface
		rad := style.radius if style.has_radius else th.radius.md
		kids := render_children_slice(pass, node, depth)
		record_node_geometry(pass, node.id, style.width if style.has_width else 320, style.height if style.has_height else 80)
		return sk.col(..kids, spacing = 6, padding = pad, bg = bg, radius = rad, cross_align = .Center)

	case "Grid":
		cols_n := int(parse_node_f32_attr(pass, node, "columns", 2, true))
		if cols_n <= 0 { cols_n = 2 }
		if cols_n > 8 { cols_n = 8 }
		sp := style.spacing if style.has_spacing else parse_node_f32_attr(pass, node, "spacing", 10, true)
		pad := style.padding if style.has_padding else parse_node_f32_attr(pass, node, "padding", 0, true)

		prev_avail := pass.avail_w
		cell_avail := max((prev_avail - pad * 2 - sp * f32(cols_n - 1)) / f32(cols_n), 160)
		pass.avail_w = cell_avail
		kids := render_children_slice(pass, node, depth)
		pass.avail_w = prev_avail

		// Build explicit flex-rows so Skald computes exact natural row height with zero overlap!
		row_count := (len(kids) + cols_n - 1) / cols_n
		rows := make([dynamic]sk.View, 0, max(row_count, 1), context.temp_allocator)
		for row_idx := 0; row_idx < row_count; row_idx += 1 {
			cells := make([dynamic]sk.View, 0, cols_n, context.temp_allocator)
			for c_idx := 0; c_idx < cols_n; c_idx += 1 {
				k_idx := row_idx * cols_n + c_idx
				if k_idx < len(kids) {
					append(&cells, sk.flex(1, kids[k_idx]))
				} else {
					append(&cells, sk.flex(1, sk.spacer(0)))
				}
			}
			append(&rows, sk.row(..cells[:], spacing = sp, width = max(prev_avail - pad * 2, 240), cross_align = .Start))
		}
		record_node_geometry(pass, node.id, prev_avail, f32(max(row_count, 1)) * 96)
		return sk.col(..rows[:], spacing = sp, padding = pad, cross_align = .Stretch)

	case "Flex":
		wt := style.flex_weight if style.has_flex else parse_node_f32_attr(pass, node, "weight", 1, true)
		if wt <= 0 { wt = 1 }
		min_m := parse_node_f32_attr(pass, node, "minMain", 0, true)
		kids := render_children_slice(pass, node, depth)
		child: sk.View = sk.spacer(0)
		if len(kids) == 1 {
			child = kids[0]
		} else if len(kids) > 1 {
			child = sk.col(..kids, spacing = 8, cross_align = .Stretch)
		}
		record_node_geometry(pass, node.id, pass.avail_w * 0.5, 40)
		return sk.flex(wt, child, min_main = min_m)

	case "Spacer":
		sz := parse_node_f32_attr(pass, node, "size", parse_node_f32_attr(pass, node, "minLength", 12, true), true)
		return sk.spacer(sz)

	case "Divider":
		vert := parse_node_bool_attr(node, "vertical", false)
		thick := parse_node_f32_attr(pass, node, "thickness", 1, true)
		col := style.border_color if style.has_border else th.color.border
		return sk.divider(ctx, vertical = vert, color = col, thickness = thick)

	case "ScrollView":
		w := style.width if style.has_width else parse_node_f32_attr(pass, node, "width", 0, true)
		h := style.height if style.has_height else parse_node_f32_attr(pass, node, "height", 280, true)
		horiz := parse_node_bool_attr(node, "horizontal", false)
		kids := render_children_slice(pass, node, depth)
		content := sk.col(..kids, spacing = 10, padding = 6, cross_align = .Stretch)
		scroll_y := pass.engine.scroll_offsets[node.id]
		if !pass.is_lifecycle {
			bridge.geometry_update_node(&pass.engine.geometry, node.id,
				bridge.C_Rect{x = 16, y = f64(pass.cursor_y), width = f64(w if w > 0 else pass.avail_w), height = f64(h if h > 0 else 280)},
				true, pass.z_counter + 1,
				true, bridge.C_Scroll_Metrics{
					offset_y        = scroll_y,
					content_width   = f64(pass.avail_w),
					content_height  = f64(max(len(kids), 1) * 44),
					viewport_width  = f64(w if w > 0 else pass.avail_w),
					viewport_height = f64(h if h > 0 else 280),
				},
				false, "")
		}
		return sk.scroll(ctx, {w, h}, content, id = wid, wheel_step = 42, focusable = true, horizontal = horiz)

	case "SplitView":
		kids := render_children_slice(pass, node, depth)
		if len(kids) < 2 {
			return sk.col(..kids, spacing = 10, cross_align = .Stretch)
		}
		return sk.row(sk.flex(1, kids[0]), sk.divider(ctx, vertical = true), sk.flex(1, kids[1]), spacing = 12, cross_align = .Stretch)

	case "Card", "Section":
		sp := style.spacing if style.has_spacing else parse_node_f32_attr(pass, node, "spacing", 10, true)
		pad := style.padding if style.has_padding else parse_node_f32_attr(pass, node, "padding", 16, true)
		bg := style.bg if style.has_bg else th.color.surface
		rad := style.radius if style.has_radius else th.radius.lg
		sh := f32(style.shadow_level * 4) if style.has_shadow else f32(0)

		prev_avail := pass.avail_w
		inner_w := max(prev_avail - pad * 2 - 4, 160)
		pass.avail_w = inner_w

		items := make([dynamic]sk.View, 0, len(node.child_ids) + 2, context.temp_allocator)
		bold_f := sk.font_bold(ctx.renderer) if ctx.renderer != nil else 0
		if ttl, ht := bridge.fyre_node_attr(node, "title"); ht && len(ttl) > 0 {
			append(&items, make_adaptive_text(ctx.renderer, ttl, th.color.fg, th.font.size_lg, bold_f, inner_w))
		} else if hdr, hh := bridge.fyre_node_attr(node, "header"); hh && len(hdr) > 0 {
			append(&items, make_adaptive_text(ctx.renderer, hdr, th.color.fg, th.font.size_lg, bold_f, inner_w))
		}
		if sub, hs := bridge.fyre_node_attr(node, "subtitle"); hs && len(sub) > 0 {
			append(&items, make_adaptive_text(ctx.renderer, sub, th.color.fg_muted, th.font.size_sm, 0, inner_w))
		}
		for v in render_children_slice(pass, node, depth) {
			append(&items, v)
		}
		pass.avail_w = prev_avail

		record_node_geometry(pass, node.id, prev_avail, f32(max(len(items), 1)) * 34 + pad * 2)
		inner := sk.col(..items[:], spacing = sp, padding = pad, bg = bg, radius = rad, shadow = sh, cross_align = .Stretch)
		// Subtle hairline border so cards read crisply in BOTH Light and Dark themes (`SPEC.md` §10.5)!
		border_c := style.border_color if style.has_border else th.color.border
		border_w := style.border_width if style.has_border else f32(1)
		return sk.col(inner, padding = border_w, bg = border_c, radius = rad + border_w, cross_align = .Stretch)

	case "ListFrame":
		kids := render_children_slice(pass, node, depth)
		if len(kids) == 0 { return sk.spacer(0) }
		return sk.list_frame(ctx, kids[0], ..kids[1:])

	case "FormRow":
		lbl, _ := bridge.fyre_node_attr(node, "label")
		lw := parse_node_f32_attr(pass, node, "labelWidth", 140, true)
		prev_avail := pass.avail_w
		pass.avail_w = max(prev_avail - lw - 16, 160)
		kids := render_children_slice(pass, node, depth)
		pass.avail_w = prev_avail
		ctrl: sk.View = sk.spacer(0)
		if len(kids) == 1 { ctrl = kids[0] } else if len(kids) > 1 { ctrl = sk.row(..kids, spacing = 8, cross_align = .Center) }
		return sk.form_row(ctx, lbl, ctrl, label_width = lw, spacing = 12)

	case "SectionHeader":
		ttl, _ := bridge.fyre_node_attr(node, "title")
		if len(ttl) == 0 { ttl = collect_text_content(pass.store, node) }
		return sk.section_header(ctx, ttl)

	case "EmptyState":
		ttl, _ := bridge.fyre_node_attr(node, "title")
		desc, _ := bridge.fyre_node_attr(node, "description")
		act_view: sk.View = sk.spacer(0)
		if slot_id, has_slot := find_template_slot_child(pass.store, node, "action"); has_slot {
			act_view = render_node(pass, slot_id, depth + 1)
		}
		return sk.empty_state(ctx, ttl, desc, act_view)

	case "Template":
		return sk.spacer(0)

	// ---- Typography & Text --------------------------------------------------
	case "Text", "Title", "SelectableText", "Label":
		txt := collect_text_content(pass.store, node)
		if node.tag == "Label" {
			if t, ok := bridge.fyre_node_attr(node, "title"); ok && len(t) > 0 { txt = t }
		}
		// Lifecycle template dynamic context substitution (`<Text context="errorMessage|statusCode|failedURL">`)
		if ctx_attr, has_ctx := bridge.fyre_node_attr(node, "context"); has_ctx {
			switch ctx_attr {
			case "errorMessage": txt = pass.lifecycle_err_msg if pass.is_lifecycle else pass.engine.navigation.last_nav_error
			case "statusCode":   txt = pass.lifecycle_status if pass.is_lifecycle else "HTTP 200"
			case "failedURL":    txt = pass.lifecycle_fail_url if pass.is_lifecycle else pass.engine.navigation.current_url
			}
		}

		// Check structural constraint: inline non-text child inside <Text> (`FYRE-VIEW-002`)
		if node.tag == "Text" {
			for cid in node.child_ids {
				if ch, ok := bridge.node_store_get(pass.store, cid); ok && ch.kind == .Element && ch.tag != "Text" {
					diagnostics_emit(&pass.engine.diagnostics, bridge.DIAG_VIEW_CONSTRAINT, .Warning, "view",
						fmt.tprintf("Invalid inline child <%s> inside <Text>; flattened gracefully.", ch.tag),
						fmt.tprintf("<Text#%d>", node.id))
				}
			}
		}

		fs := style.font_size if style.has_font_size else (th.font.size_xl if node.tag == "Title" else th.font.size_md)
		fg := style.fg if style.has_fg else th.color.fg
		if style.has_opacity { fg[3] *= style.opacity }

		fnt: sk.Font = 0
		if style.has_font_family && ctx.renderer != nil {
			if h, ok := font_registry_resolve(&pass.engine.fonts, style.font_family, ctx.renderer); ok {
				fnt = h
			}
		}
		if fnt == 0 && style.monospace && ctx.renderer != nil {
			fnt = font_registry_monospace(&pass.engine.fonts, ctx.renderer)
		}
		if fnt == 0 && ctx.renderer != nil {
			if (style.bold || node.tag == "Title") && style.italic {
				fnt = sk.font_bold_italic(ctx.renderer)
			} else if style.bold || node.tag == "Title" {
				fnt = sk.font_bold(ctx.renderer)
			} else if style.italic {
				fnt = sk.font_italic(ctx.renderer)
			}
		}

		limit_w := style.max_width if style.has_max_width else parse_node_f32_attr(pass, node, "maxWidth", max(pass.avail_w - 8, 140), true)
		// Only engage Skald's fixed-width wrapping when natural text width exceeds container width
		// (prevents short labels inside Row/Col from reserving full avail_w!).
		mw: f32 = 0
		if style.has_max_width {
			mw = limit_w
		} else if ctx.renderer != nil {
			nat_w, _ := sk.measure_text(ctx.renderer, txt, fs, fnt)
			if nat_w > limit_w {
				mw = limit_w
			}
		} else if f32(len(txt)) * fs * 0.56 > limit_w {
			mw = limit_w
		}
		record_node_geometry(pass, node.id, min(limit_w, f32(max(len(txt), 4)) * fs * 0.55), fs * 1.5, txt)

		v: sk.View
		if node.tag == "SelectableText" {
			v = sk.text_selectable(ctx, txt, fg, size = fs, font = fnt, max_width = mw, id = wid)
		} else {
			v = sk.text(txt, fg, size = fs, font = fnt, max_width = mw)
		}
		if style.has_bg || style.has_padding || style.has_px || style.has_py {
			pad := style.padding if style.has_padding else max(style.px, style.py)
			rad := style.radius if style.has_radius else 0
			return sk.col(v, padding = pad, bg = style.bg, radius = rad)
		}
		return v

	case "RichText":
		txt := collect_text_content(pass.store, node)
		spans := make([dynamic]sk.Text_Span, 0, max(len(node.child_ids), 1), context.temp_allocator)
		for cid in node.child_ids {
			ch, ok := bridge.node_store_get(pass.store, cid)
			if !ok { continue }
			if ch.kind == .Text {
				append(&spans, sk.span(ch.text))
			} else if ch.tag == "Text" {
				t := collect_text_content(pass.store, ch)
				cs := resolve_node_style(&pass.engine.modifiers, ch, .Text, th, &pass.engine.diagnostics)
				if cs.bold {
					append(&spans, sk.span_bold(t))
				} else if cs.italic {
					append(&spans, sk.span_italic(t))
				} else {
					append(&spans, sk.Text_Span{str = t, color = cs.fg if cs.has_fg else sk.Color{}})
				}
			}
		}
		if len(spans) == 0 { append(&spans, sk.span(txt)) }
		mw := parse_node_f32_attr(pass, node, "maxWidth", max(pass.avail_w - 64, 240), true)
		record_node_geometry(pass, node.id, mw, 26, txt)
		return sk.rich_text(ctx, spans[:], style.fg if style.has_fg else th.color.fg, size = style.font_size if style.has_font_size else th.font.size_md, max_width = mw, id = wid)

	case "CodeBlock":
		txt := collect_text_content(pass.store, node)
		mono := font_registry_monospace(&pass.engine.fonts, ctx.renderer)
		fs := style.font_size if style.has_font_size else f32(12.5)
		record_node_geometry(pass, node.id, pass.avail_w - 64, 48, txt)
		return sk.col(
			sk.text_selectable(ctx, txt, style.fg if style.has_fg else th.color.fg, size = fs, font = mono, max_width = max(pass.avail_w - 84, 240), id = wid),
			padding = 12,
			bg = style.bg if style.has_bg else th.color.elevated,
			radius = th.radius.md,
			cross_align = .Stretch,
		)

	case "Kbd":
		txt := collect_text_content(pass.store, node)
		return sk.kbd(ctx, txt)

	// ---- Buttons & Links ----------------------------------------------------
	case "Button":
		lbl, has_t := bridge.fyre_node_attr(node, "title")
		if !has_t || len(lbl) == 0 { lbl = collect_text_content(pass.store, node) }
		if len(lbl) == 0 { lbl = "Button" }

		bg := style.bg
		fg := style.fg
		variant, _ := bridge.fyre_node_attr(node, "variant")
		role_attr, _ := bridge.fyre_node_attr(node, "role")
		if !style.has_bg {
			switch variant {
			case "primary", "prominent": bg = th.color.primary; fg = th.color.on_primary
			case "danger", "destructive": bg = th.color.danger; fg = th.color.on_primary
			case "success": bg = th.color.success; fg = th.color.on_primary
			case "plain", "ghost": bg = th.color.surface; fg = th.color.fg
			case:
				if role_attr == "destructive" {
					bg = th.color.danger; fg = th.color.on_primary
				} else {
					bg = th.color.elevated; fg = th.color.fg
				}
			}
		}
		if fg[3] == 0 { fg = th.color.fg }

		msg: Fyre_Skald_Msg = Fyre_Msg_Activate{node_id = node.id}
		if act, has_act := bridge.fyre_node_attr(node, "action"); has_act && (act == "retry" || act == "reload" || act == "back") {
			msg = Fyre_Msg_Lifecycle_Action{action = act}
		}
		if disabled {
			msg = Fyre_Msg_Noop{}
		}

		rad := style.radius if style.has_radius else th.radius.md
		bw := style.width if style.has_width else f32(0)
		record_node_geometry(pass, node.id, bw if bw > 0 else max(f32(len(lbl)) * 9 + 28, 84), 36, lbl)
		return sk.button(ctx, lbl, msg, id = wid, bg = bg, fg = fg, radius = rad, padding = {14, 8}, width = bw, disabled = disabled)

	case "Link", "NavigationLink":
		lbl, has_t := bridge.fyre_node_attr(node, "title")
		if !has_t || len(lbl) == 0 { lbl = collect_text_content(pass.store, node) }
		href, has_h := bridge.fyre_node_attr(node, "destination")
		if !has_h { href, _ = bridge.fyre_node_attr(node, "href") }
		if len(lbl) == 0 { lbl = href }
		msg: Fyre_Skald_Msg = Fyre_Msg_Noop{} if disabled else Fyre_Msg_Link_Click{node_id = node.id, href = href}
		record_node_geometry(pass, node.id, max(f32(len(lbl)) * 8, 60), 24, lbl)
		return sk.link(ctx, lbl, msg, id = wid, color = style.fg if style.has_fg else th.color.primary, disabled = disabled)

	case "ShareLink":
		lbl, has_t := bridge.fyre_node_attr(node, "title")
		if !has_t || len(lbl) == 0 { lbl = collect_text_content(pass.store, node) }
		if len(lbl) == 0 { lbl = "Share" }
		url, has_u := bridge.fyre_node_attr(node, "item")
		if !has_u { url, _ = bridge.fyre_node_attr(node, "url") }
		msg: Fyre_Skald_Msg = Fyre_Msg_Share_Click{node_id = node.id, url = url, title = lbl}
		record_node_geometry(pass, node.id, 110, 34, lbl)
		return sk.button(ctx, lbl, msg, id = wid, bg = th.color.primary, fg = th.color.on_primary, radius = th.radius.md, padding = {14, 8})

	// ---- Strictly Unidirectional Form Controls ------------------------------
	case "TextField", "TextInput", "SecureField", "TextEditor", "SearchField":
		val, _, _ := bridge.node_store_displayed_text(pass.store, node.id)
		ph, _ := bridge.fyre_node_attr(node, "placeholder")
		is_pw := node.tag == "SecureField" || parse_node_bool_attr(node, "password", false)
		is_ml := node.tag == "TextEditor" || parse_node_bool_attr(node, "multiline", false)
		is_wrap := is_ml || parse_node_bool_attr(node, "wrap", false)
		is_inv := parse_node_bool_attr(node, "invalid", false)
		err_str, _ := bridge.fyre_node_attr(node, "error")
		max_c := int(parse_node_f32_attr(pass, node, "maxChars", 0, true))
		default_w := min(max(pass.avail_w, 160), 280)
		w := style.width if style.has_width else parse_node_f32_attr(pass, node, "width", default_w, true)
		h := style.height if style.has_height else (f32(96) if is_ml else f32(0))
		record_node_geometry(pass, node.id, w, h if h > 0 else 36, val)
		return sk.text_input(
			ctx,
			val,
			node.id,
			cb_text_edit,
			id = wid,
			placeholder = ph,
			width = w,
			height = h,
			disabled = disabled,
			multiline = is_ml,
			wrap = is_wrap,
			password = is_pw,
			clear_button = node.tag == "SearchField",
			escape_clears = node.tag == "SearchField",
			invalid = is_inv,
			error = err_str,
			max_chars = max_c,
		)

	case "NumberInput":
		val := f64(parse_node_f32_attr(pass, node, "value", 0))
		if node.has_control_state {
			if ncs, ok := node.control_state.(bridge.Control_State_Numeric); ok { val = ncs.value }
		}
		mn := f64(parse_node_f32_attr(pass, node, "min", -1_000_000))
		mx := f64(parse_node_f32_attr(pass, node, "max", 1_000_000))
		if mn > mx {
			diagnostics_emit(&pass.engine.diagnostics, bridge.DIAG_ATTR_SANITIZED, .Warning, "attribute",
				"Inverted min > max range on <NumberInput>; clamping bounds.", fmt.tprintf("<NumberInput#%d>", node.id))
			mn, mx = mx, mn
		}
		st := f64(parse_node_f32_attr(pass, node, "step", 1, true))
		dec := int(parse_node_f32_attr(pass, node, "decimals", 0, true))
		record_node_geometry(pass, node.id, 140, 36, fmt.tprintf("%.0f", val))
		return sk.number_input(ctx, val, node.id, cb_number_edit, id = wid, step = st, min_value = mn, max_value = mx, decimals = dec, disabled = disabled)

	case "Checkbox":
		checked := parse_node_bool_attr(node, "checked", false)
		if node.has_control_state {
			if bcs, ok := node.control_state.(bridge.Control_State_Checked); ok { checked = bcs.value }
		}
		lbl, has_l := bridge.fyre_node_attr(node, "label")
		if !has_l || len(lbl) == 0 { lbl = collect_text_content(pass.store, node) }
		record_node_geometry(pass, node.id, max(f32(len(lbl)) * 8 + 36, 120), 28, lbl)
		return sk.checkbox(ctx, checked, lbl, node.id, cb_bool_edit, id = wid, disabled = disabled)

	case "Toggle", "Switch":
		on := parse_node_bool_attr(node, "checked", false)
		if _, has_ison := bridge.fyre_node_attr(node, "isOn"); has_ison {
			on = parse_node_bool_attr(node, "isOn", false, true, pass)
		}
		if node.has_control_state {
			if bcs, ok := node.control_state.(bridge.Control_State_Checked); ok { on = bcs.value }
		}
		lbl, has_l := bridge.fyre_node_attr(node, "label")
		if !has_l || len(lbl) == 0 { lbl = collect_text_content(pass.store, node) }
		record_node_geometry(pass, node.id, max(f32(len(lbl)) * 8 + 64, 140), 28, lbl)
		return sk.toggle(ctx, on, lbl, node.id, cb_bool_edit, id = wid, disabled = disabled)

	case "RadioGroup":
		opts_raw, _ := bridge.fyre_node_attr(node, "options")
		opts := parse_csv_options(opts_raw)
		if len(opts) == 0 { opts = []string{"Option A", "Option B"} }
		val, _ := bridge.fyre_node_attr(node, "value")
		if node.has_control_state {
			if scs, ok := node.control_state.(bridge.Control_State_Selection); ok && len(scs.values) > 0 { val = scs.values[0] }
		}
		sel_idx := 0
		for o, i in opts { if o == val { sel_idx = i; break } }
		dir := sk.Stack_Direction.Column
		if d_attr, ok := bridge.fyre_node_attr(node, "direction"); ok && d_attr == "row" { dir = .Row }
		record_node_geometry(pass, node.id, 220, f32(len(opts)) * 28, val)
		return sk.radio_group(ctx, opts, sel_idx, Radio_Payload{node_id = node.id, options = opts}, cb_radio_or_seg_edit, id = wid, direction = dir, disabled = disabled)

	case "Select", "Picker":
		opts_raw, _ := bridge.fyre_node_attr(node, "options")
		opts := parse_csv_options(opts_raw)
		if len(opts) == 0 { opts = []string{"Default"} }
		val, has_v := bridge.fyre_node_attr(node, "value")
		if !has_v { val, _ = bridge.fyre_node_attr(node, "selection") }
		if node.has_control_state {
			if scs, ok := node.control_state.(bridge.Control_State_Selection); ok && len(scs.values) > 0 { val = scs.values[0] }
		}
		ph, _ := bridge.fyre_node_attr(node, "placeholder")
		w := style.width if style.has_width else f32(220)
		record_node_geometry(pass, node.id, w, 36, val)
		return sk.select(ctx, val, opts, node.id, cb_select_edit, id = wid, width = w, placeholder = ph, disabled = disabled)

	case "Combobox":
		opts_raw, _ := bridge.fyre_node_attr(node, "options")
		opts := parse_csv_options(opts_raw)
		if len(opts) == 0 { opts = []string{"Default"} }
		val, _ := bridge.fyre_node_attr(node, "value")
		if node.has_control_state {
			if scs, ok := node.control_state.(bridge.Control_State_Selection); ok && len(scs.values) > 0 { val = scs.values[0] }
		}
		ph, _ := bridge.fyre_node_attr(node, "placeholder")
		w := style.width if style.has_width else f32(240)
		record_node_geometry(pass, node.id, w, 36, val)
		return sk.combobox(ctx, val, opts, node.id, cb_select_edit, id = wid, width = w, placeholder = ph, disabled = disabled)

	case "SegmentedControl":
		opts_raw, _ := bridge.fyre_node_attr(node, "options")
		opts := parse_csv_options(opts_raw)
		if len(opts) == 0 { opts = []string{"First", "Second"} }
		val, _ := bridge.fyre_node_attr(node, "value")
		if node.has_control_state {
			if scs, ok := node.control_state.(bridge.Control_State_Selection); ok && len(scs.values) > 0 { val = scs.values[0] }
		}
		sel_idx := int(parse_node_f32_attr(pass, node, "selected", 0, true))
		for o, i in opts { if o == val { sel_idx = i; break } }
		record_node_geometry(pass, node.id, f32(len(opts)) * 96, 36, val)
		return sk.segmented(ctx, opts, sel_idx, Radio_Payload{node_id = node.id, options = opts}, cb_radio_or_seg_edit, id = wid, disabled = disabled)

	case "Slider":
		val := parse_node_f32_attr(pass, node, "value", 0.5)
		if node.has_control_state {
			if ncs, ok := node.control_state.(bridge.Control_State_Numeric); ok { val = f32(ncs.value) }
		}
		mn := parse_node_f32_attr(pass, node, "min", 0)
		mx := parse_node_f32_attr(pass, node, "max", 100)
		if mn > mx {
			diagnostics_emit(&pass.engine.diagnostics, bridge.DIAG_ATTR_SANITIZED, .Warning, "attribute",
				"Inverted min > max range on <Slider>; swapping bounds.", fmt.tprintf("<Slider#%d>", node.id))
			mn, mx = mx, mn
		}
		step := parse_node_f32_attr(pass, node, "step", 0, true)
		w := style.width if style.has_width else f32(260)
		record_node_geometry(pass, node.id, w, 28, fmt.tprintf("%.1f", val))
		return sk.slider(ctx, val, node.id, cb_slider_edit, id = wid, min_value = mn, max_value = mx, step = step, width = w, disabled = disabled)

	case "Stepper":
		// Supports both visual wizard steps (`steps="A,B,C" current="1"`) AND numeric +/- stepper (`value="..."`)!
		if steps_raw, has_steps := bridge.fyre_node_attr(node, "steps"); has_steps && len(steps_raw) > 0 {
			steps := parse_csv_options(steps_raw)
			cur := int(parse_node_f32_attr(pass, node, "current", 0, true))
			record_node_geometry(pass, node.id, 340, 48)
			return sk.stepper(ctx, steps, cur)
		}
		val := f64(parse_node_f32_attr(pass, node, "value", 0))
		if node.has_control_state {
			if ncs, ok := node.control_state.(bridge.Control_State_Numeric); ok { val = ncs.value }
		}
		mn := f64(parse_node_f32_attr(pass, node, "min", 0))
		mx := f64(parse_node_f32_attr(pass, node, "max", 100))
		st := f64(parse_node_f32_attr(pass, node, "step", 1, true))
		record_node_geometry(pass, node.id, 140, 36, fmt.tprintf("%.0f", val))
		return sk.number_input(ctx, val, node.id, cb_number_edit, id = wid, step = st, min_value = mn, max_value = mx, disabled = disabled)

	case "Rating":
		val := int(parse_node_f32_attr(pass, node, "value", 3, true))
		if node.has_control_state {
			if ncs, ok := node.control_state.(bridge.Control_State_Numeric); ok { val = int(ncs.value) }
		}
		mx := int(parse_node_f32_attr(pass, node, "max", 5, true))
		record_node_geometry(pass, node.id, f32(mx) * 24, 28)
		return sk.rating(ctx, val, node.id, cb_rating_edit, id = wid, max_value = max(mx, 1), disabled = disabled)

	case "DatePicker":
		raw, _ := bridge.fyre_node_attr(node, "value")
		if node.has_control_state {
			if dcs, ok := node.control_state.(bridge.Control_State_Date); ok { raw = dcs.iso8601 }
		}
		d := parse_iso_date(raw)
		ph, _ := bridge.fyre_node_attr(node, "placeholder")
		record_node_geometry(pass, node.id, 180, 36, raw)
		return sk.date_picker(ctx, d, node.id, cb_date_edit, id = wid, width = 180, placeholder = ph, disabled = disabled)

	case "TimePicker":
		raw, _ := bridge.fyre_node_attr(node, "value")
		if node.has_control_state {
			if tcs, ok := node.control_state.(bridge.Control_State_Text); ok { raw = tcs.value }
		}
		tm := parse_iso_time(raw)
		ph, _ := bridge.fyre_node_attr(node, "placeholder")
		mstep := int(parse_node_f32_attr(pass, node, "minuteStep", 15, true))
		record_node_geometry(pass, node.id, 160, 36, raw)
		return sk.time_picker(ctx, tm, node.id, cb_time_edit, id = wid, width = 160, placeholder = ph, minute_step = max(mstep, 1), disabled = disabled)

	case "ColorPicker":
		raw, _ := bridge.fyre_node_attr(node, "value")
		if node.has_control_state {
			if ccs, ok := node.control_state.(bridge.Control_State_Color); ok { raw = ccs.css_value }
		}
		col, ok := parse_css_color(raw)
		if !ok { col = th.color.primary }
		record_node_geometry(pass, node.id, 140, 36, raw)
		return sk.color_picker(ctx, col, node.id, cb_color_edit, id = wid, width = 140, disabled = disabled)

	// ---- Indicators & Decorations -------------------------------------------
	case "ProgressView", "ProgressBar":
		val := parse_node_f32_attr(pass, node, "value", 0.5, true)
		tot := parse_node_f32_attr(pass, node, "total", 1.0, true)
		indet := parse_node_bool_attr(node, "indeterminate", false)
		frac := clamp(val / tot, 0, 1) if tot > 0 else 0
		w := style.width if style.has_width else f32(280)
		record_node_geometry(pass, node.id, w, 12)
		return sk.progress(ctx, frac, width = w, height = 8, color_fill = style.fg if style.has_fg else th.color.primary, indeterminate = indet)

	case "Spinner":
		sz := parse_node_f32_attr(pass, node, "size", 24, true)
		record_node_geometry(pass, node.id, sz, sz)
		return sk.spinner(ctx, size = sz, color = style.fg if style.has_fg else th.color.primary)

	case "Gauge":
		val := parse_node_f32_attr(pass, node, "value", 0.65)
		mn := parse_node_f32_attr(pass, node, "min", 0)
		mx := parse_node_f32_attr(pass, node, "max", 1)
		frac := clamp((val - mn) / max(mx - mn, 0.0001), 0, 1)
		sz := parse_node_f32_attr(pass, node, "size", 68, true)
		lbl, _ := bridge.fyre_node_attr(node, "label")
		record_node_geometry(pass, node.id, sz, sz + 20, lbl)
		g := sk.gauge(ctx, frac, size = sz, color = style.fg if style.has_fg else th.color.primary)
		if len(lbl) > 0 {
			return sk.col(g, sk.text(lbl, th.color.fg_muted, th.font.size_xs), spacing = 4, cross_align = .Center)
		}
		return g

	case "Badge":
		lbl := collect_text_content(pass.store, node)
		tone_raw, _ := bridge.fyre_node_attr(node, "tone")
		record_node_geometry(pass, node.id, max(f32(len(lbl)) * 8 + 16, 36), 24, lbl)
		return sk.badge(ctx, lbl, tone = tone_from_attr(tone_raw), bg = style.bg, fg = style.fg)

	case "Chip":
		lbl, has_l := bridge.fyre_node_attr(node, "label")
		if !has_l || len(lbl) == 0 { lbl = collect_text_content(pass.store, node) }
		tone_raw, _ := bridge.fyre_node_attr(node, "tone")
		Chip_Sub :: struct { label: string, tone: sk.Badge_Tone, wid: sk.Widget_ID }
		chip_view :: proc(st: Chip_Sub, sub_ctx: ^sk.Ctx(Node_Local_Msg)) -> sk.View {
			on_close :: proc(l: string) -> Node_Local_Msg { return Local_Str_Close(l) }
			return sk.chip(sub_ctx, st.label, on_close, id = st.wid, tone = st.tone)
		}
		record_node_geometry(pass, node.id, max(f32(len(lbl)) * 8 + 32, 60), 26, lbl)
		return sk.map_msg_for(ctx, node.id, Chip_Sub{label = lbl, tone = tone_from_attr(tone_raw), wid = wid}, chip_view, wrap_local_chip_close)

	case "Avatar":
		init_str, _ := bridge.fyre_node_attr(node, "initials")
		if len(init_str) == 0 { init_str = "FY" }
		sz := parse_node_f32_attr(pass, node, "size", 36, true)
		record_node_geometry(pass, node.id, sz, sz, init_str)
		return sk.avatar(ctx, init_str, size = sz, bg = style.bg, fg = style.fg)

	case "Alert", "Banner":
		ttl, _ := bridge.fyre_node_attr(node, "title")
		desc, has_d := bridge.fyre_node_attr(node, "description")
		if !has_d { desc, _ = bridge.fyre_node_attr(node, "message") }
		if len(desc) == 0 { desc = collect_text_content(pass.store, node) }
		tone_raw, _ := bridge.fyre_node_attr(node, "tone")
		record_node_geometry(pass, node.id, pass.avail_w - 48, 56, ttl)
		return sk.alert(ctx, ttl, desc, tone = tone_from_attr(tone_raw))

	case "Toast":
		vis := parse_node_bool_attr(node, "visible", false, true, pass)
		msg_str, _ := bridge.fyre_node_attr(node, "message")
		if len(msg_str) == 0 { msg_str = collect_text_content(pass.store, node) }
		kind_raw, _ := bridge.fyre_node_attr(node, "kind")
		tk := sk.Toast_Kind.Info
		switch kind_raw {
		case "success": tk = .Success
		case "warning": tk = .Warning
		case "danger", "error": tk = .Danger
		}
		Toast_Sub :: struct { vis: bool, msg: string, kind: sk.Toast_Kind, wid: sk.Widget_ID }
		toast_view :: proc(st: Toast_Sub, sub_ctx: ^sk.Ctx(Node_Local_Msg)) -> sk.View {
			on_close :: proc() -> Node_Local_Msg { return Local_Dismiss{} }
			return sk.toast(sub_ctx, st.vis, st.msg, on_close, kind = st.kind, id = st.wid)
		}
		return sk.map_msg_for(ctx, node.id, Toast_Sub{vis = vis, msg = msg_str, kind = tk, wid = wid}, toast_view, wrap_local_dismiss)

	// ---- Data, Virtualization, Navigation & Overlays ------------------------
	case "List", "VirtualList":
		// 10,000-row true viewport virtualization (`SPEC.md` §10.2 & §12.2)!
		virt_count := int(parse_node_f32_attr(pass, node, "virtualCount", parse_node_f32_attr(pass, node, "itemCount", 0, true), true))
		row_h := parse_node_f32_attr(pass, node, "rowHeight", 34, true)
		vh := style.height if style.has_height else parse_node_f32_attr(pass, node, "height", 260, true)
		vw := style.width if style.has_width else max(pass.avail_w - 64, 320)

		if virt_count > 0 {
			filter_txt, _ := bridge.fyre_node_attr(node, "filter")
			VList_State :: struct {
				node_id: bridge.Node_ID,
				filter:  string,
			}
			vlist_row_builder :: proc(rctx: ^sk.Ctx(Fyre_Skald_Msg), st: VList_State, idx: int) -> sk.View {
				rth := rctx.theme
				bg := rth.color.surface if idx % 2 == 0 else rth.color.elevated
				label := fmt.tprintf("Row #%05d — Virtualized Skald Item%s", idx + 1, fmt.tprintf(" (filter: %s)", st.filter) if len(st.filter) > 0 else "")
				return sk.row(
					sk.badge(rctx, fmt.tprintf("#%d", idx + 1), tone = .Neutral),
					sk.text(label, rth.color.fg, rth.font.size_sm),
					spacing = 10,
					padding = 6,
					bg = bg,
					radius = rth.radius.sm,
					cross_align = .Center,
				)
			}
			vlist_row_key :: proc(st: VList_State, idx: int) -> u64 {
				return (st.node_id << 32) | u64(idx + 1)
			}
			scroll_y := pass.engine.scroll_offsets[node.id]
			if !pass.is_lifecycle {
				bridge.geometry_update_node(&pass.engine.geometry, node.id,
					bridge.C_Rect{x = 16, y = f64(pass.cursor_y), width = f64(vw), height = f64(vh)},
					true, pass.z_counter + 1,
					true, bridge.C_Scroll_Metrics{
						offset_y        = scroll_y,
						content_width   = f64(vw),
						content_height  = f64(virt_count) * f64(row_h),
						viewport_width  = f64(vw),
						viewport_height = f64(vh),
					},
					false, "")
			}
			return sk.virtual_list(ctx, VList_State{node_id = node.id, filter = filter_txt}, virt_count, row_h, {vw, vh}, vlist_row_builder, vlist_row_key, id = wid, overscan = 4)
		}

		kids := render_children_slice(pass, node, depth)
		record_node_geometry(pass, node.id, vw, vh)
		return sk.scroll(ctx, {vw, vh}, sk.col(..kids, spacing = 6, padding = 4, cross_align = .Stretch), id = wid, wheel_step = 36)

	case "Table":
		col_titles := make([dynamic]string, 0, 8, context.temp_allocator)
		row_nodes := make([dynamic]^bridge.Fyre_Node, 0, 16, context.temp_allocator)
		for cid in node.child_ids {
			ch, ok := bridge.node_store_get(pass.store, cid)
			if !ok { continue }
			if ch.tag == "TableColumn" {
				t, _ := bridge.fyre_node_attr(ch, "title")
				if len(t) == 0 { t = collect_text_content(pass.store, ch) }
				append(&col_titles, t)
			} else if ch.tag == "TableRow" {
				append(&row_nodes, ch)
			}
		}
		if len(col_titles) == 0 {
			if cols_attr, ok := bridge.fyre_node_attr(node, "columns"); ok {
				for c in parse_csv_options(cols_attr) { append(&col_titles, c) }
			}
		}
		if len(col_titles) == 0 {
			diagnostics_emit(&pass.engine.diagnostics, bridge.DIAG_VIEW_CONSTRAINT, .Warning, "view",
				"<Table> declared 0 columns; degrading gracefully.", fmt.tprintf("<Table#%d>", node.id))
			return sk.empty_state(ctx, "Empty Table", "No columns declared.")
		}
		if len(col_titles) > MAX_TABLE_COLS {
			diagnostics_emit(&pass.engine.diagnostics, bridge.DIAG_VIEW_CONSTRAINT, .Warning, "view",
				fmt.tprintf("<Table> exceeded %d column limit; truncating.", MAX_TABLE_COLS), fmt.tprintf("<Table#%d>", node.id))
			resize(&col_titles, MAX_TABLE_COLS)
		}

		// Render header + rows cleanly in aligned flex-rows so Skald computes exact natural table height!
		bold_fnt := sk.font_bold(ctx.renderer) if ctx.renderer != nil else 0
		table_w := max(pass.avail_w - 28, 300)
		table_rows := make([dynamic]sk.View, 0, len(row_nodes) + 8, context.temp_allocator)

		hdr_cells := make([dynamic]sk.View, 0, len(col_titles), context.temp_allocator)
		for ct in col_titles {
			append(&hdr_cells, sk.flex(1, sk.text(ct, th.color.fg_muted, th.font.size_xs, font = bold_fnt)))
		}
		append(&table_rows, sk.row(..hdr_cells[:], spacing = 12, width = table_w, padding = 8, bg = th.color.elevated, radius = th.radius.sm))
		append(&table_rows, sk.divider(ctx, color = th.color.border))

		total_data_rows := 0
		for rn in row_nodes {
			rkids := render_children_slice(pass, rn, depth + 1)
			rcells := make([dynamic]sk.View, 0, len(col_titles), context.temp_allocator)
			for ci in 0 ..< len(col_titles) {
				if ci < len(rkids) {
					append(&rcells, sk.flex(1, rkids[ci]))
				} else {
					append(&rcells, sk.flex(1, sk.text("—", th.color.fg_muted, th.font.size_sm)))
				}
			}
			row_bg := th.color.surface if (total_data_rows % 2 == 1) else sk.Color{}
			append(&table_rows, sk.row(..rcells[:], spacing = 12, width = table_w, padding = 8, bg = row_bg, radius = th.radius.sm))
			total_data_rows += 1
		}
		if len(row_nodes) == 0 {
			if rows_attr, has_rows := bridge.fyre_node_attr(node, "rows"); has_rows && len(rows_attr) > 0 {
				for row_str in strings.split(rows_attr, ";", context.temp_allocator) {
					trimmed := strings.trim_space(row_str)
					if len(trimmed) == 0 { continue }
					parts := strings.split(trimmed, "|", context.temp_allocator)
					rcells := make([dynamic]sk.View, 0, len(col_titles), context.temp_allocator)
					for ci in 0 ..< len(col_titles) {
						cell_txt := strings.trim_space(parts[ci]) if ci < len(parts) else "—"
						col_fg := th.color.fg if ci == 0 else th.color.fg_muted
						append(&rcells, sk.flex(1, sk.text(cell_txt, col_fg, th.font.size_sm)))
					}
					row_bg := th.color.elevated if (total_data_rows % 2 == 1) else sk.Color{}
					append(&table_rows, sk.row(..rcells[:], spacing = 12, width = table_w, padding = 8, bg = row_bg, radius = th.radius.sm))
					total_data_rows += 1
				}
			}
		}

		record_node_geometry(pass, node.id, table_w, f32(total_data_rows + 1) * 34)
		return sk.col(..table_rows[:], spacing = 2, padding = 8, bg = th.color.bg, radius = th.radius.md, cross_align = .Stretch)

	case "TableColumn", "TableRow":
		kids := render_children_slice(pass, node, depth)
		return sk.row(..kids, spacing = 8)

	case "Tree":
		raw_rows, _ := bridge.fyre_node_attr(node, "rows")
		labels := parse_csv_options(raw_rows)
		if len(labels) == 0 { labels = []string{"src", "packages/bridge", "packages/skald"} }
		sel_raw, _ := bridge.fyre_node_attr(node, "selected")
		trows := make([]sk.Tree_Row, len(labels), context.temp_allocator)
		for lbl, i in labels {
			depth_n := 0
			clean_lbl := lbl
			for strings.has_prefix(clean_lbl, ">") {
				depth_n += 1
				clean_lbl = clean_lbl[1:]
			}
			trows[i] = sk.Tree_Row{
				depth      = depth_n,
				label      = strings.trim_space(clean_lbl),
				expandable = depth_n == 0,
				expanded   = true,
				selected   = strings.trim_space(clean_lbl) == sel_raw,
			}
		}
		Tree_Sub :: struct { rows: []sk.Tree_Row, wid: sk.Widget_ID }
		tree_view :: proc(st: Tree_Sub, sub_ctx: ^sk.Ctx(Node_Local_Msg)) -> sk.View {
			on_idx :: proc(i: int) -> Node_Local_Msg { return Local_Int_Select(i) }
			return sk.tree(sub_ctx, st.rows, on_idx, on_idx, id = st.wid)
		}
		record_node_geometry(pass, node.id, 280, f32(len(trows)) * 28)
		return sk.map_msg_for(ctx, node.id, Tree_Sub{rows = trows, wid = wid}, tree_view, wrap_local_select)

	case "TabView":
		active_idx := int(parse_node_f32_attr(pass, node, "active", 0, true))
		tab_labels := make([dynamic]string, 0, 8, context.temp_allocator)
		tab_nodes := make([dynamic]^bridge.Fyre_Node, 0, 8, context.temp_allocator)
		for cid in node.child_ids {
			ch, ok := bridge.node_store_get(pass.store, cid)
			if !ok { continue }
			if ch.tag == "Tab" {
				t, _ := bridge.fyre_node_attr(ch, "title")
				if len(t) == 0 { t = fmt.tprintf("Tab %d", len(tab_labels) + 1) }
				append(&tab_labels, t)
				append(&tab_nodes, ch)
			}
		}
		if len(tab_labels) == 0 {
			if raw_l, ok := bridge.fyre_node_attr(node, "labels"); ok {
				for l in parse_csv_options(raw_l) { append(&tab_labels, l) }
			}
		}
		if len(tab_labels) == 0 { return sk.spacer(0) }
		active_idx = clamp(active_idx, 0, len(tab_labels) - 1)

		Tabs_Sub :: struct { labels: []string, active: int, wid: sk.Widget_ID }
		tabs_view :: proc(st: Tabs_Sub, sub_ctx: ^sk.Ctx(Node_Local_Msg)) -> sk.View {
			on_chg :: proc(i: int) -> Node_Local_Msg { return Local_Int_Select(i) }
			return sk.tabs(sub_ctx, st.labels, st.active, on_chg, id = st.wid)
		}
		strip := sk.map_msg_for(ctx, node.id, Tabs_Sub{labels = tab_labels[:], active = active_idx, wid = wid}, tabs_view, wrap_local_tab)
		record_node_geometry(pass, node.id, pass.avail_w - 48, 44)
		if active_idx < len(tab_nodes) {
			body_kids := render_children_slice(pass, tab_nodes[active_idx], depth + 1)
			return sk.col(strip, sk.col(..body_kids, spacing = 8, padding = 10, bg = th.color.elevated, radius = th.radius.md, cross_align = .Stretch), spacing = 8, cross_align = .Stretch)
		}
		return strip

	case "Tab":
		kids := render_children_slice(pass, node, depth)
		return sk.col(..kids, spacing = 8, cross_align = .Stretch)

	case "Breadcrumb":
		raw_segs, _ := bridge.fyre_node_attr(node, "segments")
		segs := parse_csv_options(raw_segs)
		if len(segs) == 0 { segs = []string{"Home"} }
		sep, has_sep := bridge.fyre_node_attr(node, "separator")
		if !has_sep || len(sep) == 0 { sep = "›" }
		BC_Sub :: struct { segs: []string, sep: string }
		bc_view :: proc(st: BC_Sub, sub_ctx: ^sk.Ctx(Node_Local_Msg)) -> sk.View {
			on_sel :: proc(i: int) -> Node_Local_Msg { return Local_Int_Select(i) }
			return sk.breadcrumb(sub_ctx, st.segs, on_sel, separator = st.sep)
		}
		record_node_geometry(pass, node.id, 300, 26)
		return sk.map_msg_for(ctx, node.id, BC_Sub{segs = segs, sep = sep}, bc_view, wrap_local_select)

	case "Collapsible", "DisclosureGroup":
		ttl, _ := bridge.fyre_node_attr(node, "title")
		if len(ttl) == 0 { ttl = "Details" }
		open := parse_node_bool_attr(node, "open", false)
		if _, has_exp := bridge.fyre_node_attr(node, "isExpanded"); has_exp {
			open = parse_node_bool_attr(node, "isExpanded", false, true, pass)
		}
		kids := render_children_slice(pass, node, depth)
		body := sk.col(..kids, spacing = 8, padding = 8, cross_align = .Stretch)
		Coll_Sub :: struct { title: string, open: bool, content: sk.View, wid: sk.Widget_ID }
		coll_view :: proc(st: Coll_Sub, sub_ctx: ^sk.Ctx(Node_Local_Msg)) -> sk.View {
			on_tog :: proc(v: bool) -> Node_Local_Msg { return Local_Toggle(v) }
			return sk.collapsible(sub_ctx, st.title, st.open, on_tog, st.content, id = st.wid)
		}
		record_node_geometry(pass, node.id, pass.avail_w - 64, 42)
		return sk.map_msg_for(ctx, node.id, Coll_Sub{title = ttl, open = open, content = body, wid = wid}, coll_view, wrap_local_toggle)

	case "Accordion":
		open_idx := int(parse_node_f32_attr(pass, node, "openIndex", 0))
		secs := make([dynamic]sk.Accordion_Section, 0, len(node.child_ids), context.temp_allocator)
		for cid in node.child_ids {
			ch, ok := bridge.node_store_get(pass.store, cid)
			if !ok { continue }
			ttl, _ := bridge.fyre_node_attr(ch, "title")
			if len(ttl) == 0 { ttl = "Section" }
			ckids := render_children_slice(pass, ch, depth + 1)
			append(&secs, sk.Accordion_Section{title = ttl, content = sk.col(..ckids, spacing = 6, cross_align = .Stretch)})
		}
		if len(secs) == 0 { return sk.spacer(0) }
		Acc_Sub :: struct { secs: []sk.Accordion_Section, open: int, wid: sk.Widget_ID }
		acc_view :: proc(st: Acc_Sub, sub_ctx: ^sk.Ctx(Node_Local_Msg)) -> sk.View {
			on_tog :: proc(i: int) -> Node_Local_Msg { return Local_Int_Select(i) }
			return sk.accordion(sub_ctx, st.secs, st.open, on_tog, id = st.wid)
		}
		record_node_geometry(pass, node.id, pass.avail_w - 64, 80)
		return sk.map_msg_for(ctx, node.id, Acc_Sub{secs = secs[:], open = open_idx, wid = wid}, acc_view, wrap_local_tab)

	case "Menu":
		raw_items, _ := bridge.fyre_node_attr(node, "items")
		items := parse_csv_options(raw_items)
		btns := make([dynamic]sk.View, 0, len(items), context.temp_allocator)
		for item, i in items {
			append(&btns, sk.button(
				ctx, item,
				Fyre_Msg_Custom_Event{node_id = node.id, name = "select", detail_json = fmt.tprintf(`{{"index":%d}}`, i)},
				id = sk.widget_make_sub_id(wid, u64(i + 1)),
				bg = th.color.elevated, fg = th.color.fg, radius = th.radius.sm, padding = {10, 6},
			))
		}
		return sk.row(..btns[:], spacing = 6)

	case "Tooltip":
		tip, _ := bridge.fyre_node_attr(node, "text")
		kids := render_children_slice(pass, node, depth)
		child: sk.View = kids[0] if len(kids) > 0 else sk.spacer(0)
		return sk.tooltip(ctx, child, tip, id = wid)

	case "Sheet", "FullScreenCover", "Dialog":
		// Strictly unidirectional modal (`SPEC.md` §4.1 & §9.1):
		// Visibility comes ONLY from downward `isPresented`/`open` attribute in RenderCommit.
		// Dismissing via Escape or Close button ONLY dispatches upward `Custom_Event{name="dismiss"}`!
		open := parse_node_bool_attr(node, "open", false)
		if _, has_p := bridge.fyre_node_attr(node, "isPresented"); has_p {
			open = parse_node_bool_attr(node, "isPresented", false, true, pass)
		}
		if !open { return sk.spacer(0) }
		ttl, _ := bridge.fyre_node_attr(node, "title")
		if len(ttl) == 0 {
			ttl = "Full Screen Cover" if node.tag == "FullScreenCover" else ("Sheet" if node.tag == "Sheet" else "Dialog")
		}
		kids := render_children_slice(pass, node, depth)
		items := make([dynamic]sk.View, 0, len(kids) + 3, context.temp_allocator)
		append(&items, sk.row(
			sk.text(ttl, th.color.fg, th.font.size_lg, font = sk.font_bold(ctx.renderer) if ctx.renderer != nil else 0),
			sk.flex(1, sk.spacer(0)),
			sk.badge(ctx, node.tag, tone = .Primary),
			spacing = 8,
			cross_align = .Center,
		))
		for kv in kids { append(&items, kv) }
		append(&items, sk.button(
			ctx, "Dismiss",
			Fyre_Msg_Custom_Event{node_id = node.id, name = "dismiss"},
			id = sk.widget_make_sub_id(wid, 1),
			bg = th.color.primary, fg = th.color.on_primary, radius = th.radius.md, padding = {14, 8},
		))
		content := sk.col(..items[:], spacing = 12, cross_align = .Stretch)
		max_w: f32 = 760 if node.tag == "FullScreenCover" else 520

		Dlg_Sub :: struct { content: sk.View, max_w: f32, wid: sk.Widget_ID }
		dlg_view :: proc(st: Dlg_Sub, sub_ctx: ^sk.Ctx(Node_Local_Msg)) -> sk.View {
			on_dis :: proc() -> Node_Local_Msg { return Local_Dismiss{} }
			return sk.dialog(sub_ctx, true, st.content, on_dis, id = st.wid, max_width = st.max_w)
		}
		record_node_geometry(pass, node.id, max_w, 240, ttl)
		return sk.map_msg_for(ctx, node.id, Dlg_Sub{content = content, max_w = max_w, wid = wid}, dlg_view, wrap_local_dismiss)

	// ---- Graphics, Charts & Media -------------------------------------------
	case "Rectangle", "RoundedRectangle", "Circle", "Capsule":
		w := style.width if style.has_width else parse_node_f32_attr(pass, node, "width", parse_node_f32_attr(pass, node, "diameter", parse_node_f32_attr(pass, node, "size", 96, true), true), true)
		h := style.height if style.has_height else parse_node_f32_attr(pass, node, "height", w if node.tag == "Circle" else 56, true)
		fill_c := style.fill_color if style.has_fill else (style.bg if style.has_bg else th.color.primary)
		rad := style.radius if style.has_radius else parse_node_f32_attr(pass, node, "cornerRadius", 12 if node.tag == "RoundedRectangle" else 0, true)
		if node.tag == "Circle" || node.tag == "Capsule" { rad = 9999 }

		Shape_Data :: struct {
			kind:         string,
			fill:         sk.Color,
			has_stroke:   bool,
			stroke:       sk.Color,
			stroke_width: f32,
			radius:       f32,
		}
		sd := new(Shape_Data, context.temp_allocator)
		sd^ = Shape_Data{
			kind         = node.tag,
			fill         = fill_c,
			has_stroke   = style.has_stroke,
			stroke       = style.stroke_color,
			stroke_width = style.stroke_width if style.stroke_width > 0 else 2,
			radius       = rad,
		}
		draw_shape :: proc(d: ^Shape_Data, p: sk.Canvas_Painter) {
			b := p.bounds
			if d.kind == "Circle" {
				cx := b.x + b.w * 0.5
				cy := b.y + b.h * 0.5
				r := min(b.w, b.h) * 0.5 - (d.stroke_width if d.has_stroke else 0)
				sk.draw_circle(p.r, {cx, cy}, max(r, 1), d.fill, aa = true)
				if d.has_stroke {
					sk.draw_ring(p.r, {cx, cy}, max(r, 1), d.stroke_width, d.stroke, aa = true)
				}
			} else {
				sk.draw_rect(p.r, b, d.fill, d.radius)
				if d.has_stroke {
					sk.draw_rect_outline(p.r, b, d.stroke_width, d.stroke, radius = d.radius, aa = true)
				}
			}
		}
		record_node_geometry(pass, node.id, w, h)
		return sk.canvas(ctx, sd, draw_shape, id = wid, width = w, height = h, min_w = w, min_h = h)

	case "Canvas":
		w := style.width if style.has_width else parse_node_f32_attr(pass, node, "width", 420, true)
		h := style.height if style.has_height else parse_node_f32_attr(pass, node, "height", 160, true)
		Canvas_Data :: struct {
			bg:      sk.Color,
			border:  sk.Color,
			primary: sk.Color,
			accent:  sk.Color,
			emerald: sk.Color,
			fg:      sk.Color,
		}
		cd := new(Canvas_Data, context.temp_allocator)
		cd^ = Canvas_Data{
			bg      = style.bg if style.has_bg else th.color.elevated,
			border  = th.color.border,
			primary = th.color.primary,
			accent  = sk.rgb(0xff5a1f),
			emerald = th.color.success,
			fg      = th.color.fg,
		}
		draw_vector_scene :: proc(d: ^Canvas_Data, p: sk.Canvas_Painter) {
			b := p.bounds
			sk.draw_rect(p.r, b, d.bg, 10)
			sk.draw_rect_outline(p.r, b, 1, d.border, radius = 10, aa = true)
			// Anti-aliased cubic Bezier wave + vector discs + geometric polygon
			sk.draw_bezier(p.r,
				{b.x + 20, b.y + b.h * 0.72},
				{b.x + b.w * 0.30, b.y + b.h * 0.12},
				{b.x + b.w * 0.65, b.y + b.h * 0.92},
				{b.x + b.w - 20, b.y + b.h * 0.28},
				3.0, d.primary, aa = true,
			)
			sk.draw_arc(p.r, {b.x + 76, b.y + b.h * 0.5}, 34, -math.PI * 0.75, math.PI * 0.55, 6, d.accent, aa = true)
			sk.draw_circle(p.r, {b.x + 76, b.y + b.h * 0.5}, 12, d.emerald, aa = true)
			poly := [4][2]f32{
				{b.x + b.w - 92, b.y + b.h * 0.24},
				{b.x + b.w - 42, b.y + b.h * 0.50},
				{b.x + b.w - 92, b.y + b.h * 0.78},
				{b.x + b.w - 130, b.y + b.h * 0.50},
			}
			sk.draw_polygon(p.r, poly[:], d.accent, aa = true)
		}
		record_node_geometry(pass, node.id, w, h)
		return sk.canvas(ctx, cd, draw_vector_scene, id = wid, width = w, height = h, min_w = w, min_h = h)

	case "Sparkline":
		raw_vals, _ := bridge.fyre_node_attr(node, "values")
		parts := parse_csv_options(raw_vals)
		vals := make([dynamic]f32, 0, max(len(parts), 6), context.temp_allocator)
		for p in parts {
			if f, ok := bridge.parse_safe_f64(p); ok { append(&vals, f32(f)) }
		}
		if len(vals) < 2 {
			append(&vals, 18, 32, 26, 48, 42, 74, 65, 88)
		}
		w := style.width if style.has_width else parse_node_f32_attr(pass, node, "width", 360, true)
		h := style.height if style.has_height else parse_node_f32_attr(pass, node, "height", 96, true)
		mx := parse_node_f32_attr(pass, node, "max", 100, true)
		fill_a := parse_node_f32_attr(pass, node, "fill", 0.25, true)
		grid := parse_node_bool_attr(node, "grid", true)
		unit, _ := bridge.fyre_node_attr(node, "unit")
		record_node_geometry(pass, node.id, w, h)
		return sk.sparkline(ctx, vals[:], w, h, max = mx, color = style.fg if style.has_fg else th.color.primary, fill = fill_a, grid = grid, y_unit = unit)

	case "BarChart":
		raw_vals, _ := bridge.fyre_node_attr(node, "values")
		parts := parse_csv_options(raw_vals)
		vals := make([dynamic]f32, 0, max(len(parts), 4), context.temp_allocator)
		for p in parts {
			if f, ok := bridge.parse_safe_f64(p); ok { append(&vals, f32(f)) }
		}
		if len(vals) == 0 { append(&vals, 42, 76, 58, 92, 68) }
		w := style.width if style.has_width else parse_node_f32_attr(pass, node, "width", 360, true)
		h := style.height if style.has_height else parse_node_f32_attr(pass, node, "height", 110, true)
		Bar_Data :: struct { vals: []f32, bar: sk.Color, bg: sk.Color, border: sk.Color }
		bd := new(Bar_Data, context.temp_allocator)
		bd^ = Bar_Data{vals = vals[:], bar = style.fg if style.has_fg else th.color.primary, bg = th.color.elevated, border = th.color.border}
		draw_bars :: proc(d: ^Bar_Data, p: sk.Canvas_Painter) {
			b := p.bounds
			sk.draw_rect(p.r, b, d.bg, 8)
			sk.draw_rect_outline(p.r, b, 1, d.border, radius = 8, aa = true)
			mx: f32 = 1
			for v in d.vals { if v > mx { mx = v } }
			n := len(d.vals)
			pad: f32 = 12
			gap: f32 = 8
			bw := max((b.w - pad * 2 - gap * f32(max(n - 1, 0))) / f32(max(n, 1)), 6)
			for v, i in d.vals {
				bh := max((v / mx) * (b.h - pad * 2), 4)
				rx := b.x + pad + f32(i) * (bw + gap)
				ry := b.y + b.h - pad - bh
				sk.draw_rect(p.r, sk.Rect{rx, ry, bw, bh}, d.bar, 4)
			}
		}
		record_node_geometry(pass, node.id, w, h)
		return sk.canvas(ctx, bd, draw_bars, id = wid, width = w, height = h, min_w = w, min_h = h)

	case "Image", "AsyncImage":
		src, has_s := bridge.fyre_node_attr(node, "url")
		if !has_s || len(src) == 0 { src, has_s = bridge.fyre_node_attr(node, "src") }
		if !has_s || len(src) == 0 { src, _ = bridge.fyre_node_attr(node, "name") }
		w := style.width if style.has_width else parse_node_f32_attr(pass, node, "width", 120, true)
		h := style.height if style.has_height else parse_node_f32_attr(pass, node, "height", 120, true)
		fit := style.image_fit if style.has_content_mode else sk.Image_Fit.Contain
		tint := style.tint if style.has_tint else sk.Color{1, 1, 1, 1}
		rad := style.radius if style.has_radius else th.radius.md

		if len(src) > 0 {
			if _, uerr := bridge.sanitize_url(src, .Image); uerr != .None {
				// Allow bare bundled asset name (no colon / no slashes)
				if strings.contains_rune(src, ':') || strings.contains_rune(src, '\\') || strings.has_prefix(src, "//") {
					diagnostics_emit(&pass.engine.diagnostics, bridge.DIAG_ATTR_SANITIZED, .Warning, "attribute",
						fmt.tprintf("Blocked unsafe image URL '%s' (%v).", src, uerr), fmt.tprintf("<%s#%d>", node.tag, node.id))
					if node.tag == "AsyncImage" {
						if fid, has_f := find_template_slot_child(pass.store, node, "phase.failure"); has_f {
							return render_template_slot(pass, fid, depth + 1)
						}
					}
					return sk.alert(ctx, "Blocked Unsafe Image URL", src, tone = .Warning)
				}
			}
		}

		// Resolve bundled / decoded RGBA asset via `Image_Registry` (pre-decode <= 4096x4096 enforced!)
		if gpu_name, ok := image_registry_ensure_gpu(&pass.engine.images, src, ctx.renderer, &pass.engine.diagnostics); ok {
			record_node_geometry(pass, node.id, w, h, src)
			if node.tag == "AsyncImage" {
				if sid, has_succ := find_template_slot_child(pass.store, node, "phase.success"); has_succ {
					return sk.col(
						sk.image(ctx, gpu_name, width = w, height = h, fit = fit, tint = tint, radius = rad),
						render_template_slot(pass, sid, depth + 1),
						spacing = 6,
					)
				}
			}
			return sk.image(ctx, gpu_name, width = w, height = h, fit = fit, tint = tint, radius = rad)
		}

		// AsyncImage phase fallback slots (`phase.failure` / `phase.empty`) + `FYRE-TAG-003` missing slot
		if node.tag == "AsyncImage" {
			if len(src) == 0 {
				if eid, has_e := find_template_slot_child(pass.store, node, "phase.empty"); has_e {
					return render_template_slot(pass, eid, depth + 1)
				}
			} else {
				if fid, has_f := find_template_slot_child(pass.store, node, "phase.failure"); has_f {
					return render_template_slot(pass, fid, depth + 1)
				}
			}
			if slot_ref, has_ref := bridge.fyre_node_attr(node, "requireSlot"); has_ref {
				if _, ok := find_template_slot_child(pass.store, node, slot_ref); !ok {
					diagnostics_emit(&pass.engine.diagnostics, bridge.DIAG_TAG_MISSING_SLOT, .Warning, "tag",
						fmt.tprintf("Missing required template slot ':%s' on <AsyncImage>.", slot_ref),
						fmt.tprintf("<AsyncImage#%d>", node.id))
				}
			}
		}
		alt, _ := bridge.fyre_node_attr(node, "alt")
		if len(alt) == 0 { alt = "Image unavailable" }
		record_node_geometry(pass, node.id, w, h, alt)
		return sk.col(sk.text(alt, th.color.fg_muted, th.font.size_xs), padding = 10, width = w, height = h, bg = th.color.elevated, radius = rad, main_align = .Center, cross_align = .Center)

	case "Svg":
		// Crisp vector Faceted Glass Planes mark rendered natively via Skald `draw_polygon` (`aa = true`)!
		w := style.width if style.has_width else parse_node_f32_attr(pass, node, "width", 64, true)
		h := style.height if style.has_height else parse_node_f32_attr(pass, node, "height", w, true)
		Svg_Data :: struct { dummy: u8 }
		sd := new(Svg_Data, context.temp_allocator)
		draw_fyre_mark :: proc(_: ^Svg_Data, p: sk.Canvas_Painter) {
			b := p.bounds
			sx := b.w / 100.0
			sy := b.h / 100.0
			pt :: proc(b: sk.Rect, sx, sy, x, y: f32) -> [2]f32 { return {b.x + x * sx, b.y + y * sy} }
			// Faceted Glass Planes brand flame geometry
			outer := [5][2]f32{pt(b, sx, sy, 50, 6), pt(b, sx, sy, 84, 52), pt(b, sx, sy, 68, 92), pt(b, sx, sy, 32, 92), pt(b, sx, sy, 16, 52)}
			left_facet := [4][2]f32{pt(b, sx, sy, 50, 6), pt(b, sx, sy, 16, 52), pt(b, sx, sy, 32, 92), pt(b, sx, sy, 50, 64)}
			right_facet := [4][2]f32{pt(b, sx, sy, 50, 6), pt(b, sx, sy, 84, 52), pt(b, sx, sy, 68, 92), pt(b, sx, sy, 50, 64)}
			core := [4][2]f32{pt(b, sx, sy, 50, 34), pt(b, sx, sy, 66, 62), pt(b, sx, sy, 50, 86), pt(b, sx, sy, 34, 62)}
			sk.draw_polygon(p.r, outer[:], sk.rgb(0xea580c), aa = true)
			sk.draw_polygon(p.r, left_facet[:], sk.rgb(0xff5a1f), aa = true)
			sk.draw_polygon(p.r, right_facet[:], sk.rgb(0xf97316), aa = true)
			sk.draw_polygon(p.r, core[:], sk.rgb(0xfbbf24), aa = true)
		}
		record_node_geometry(pass, node.id, w, h, "Fyre Mark SVG")
		return sk.canvas(ctx, sd, draw_fyre_mark, id = wid, width = w, height = h, min_w = w, min_h = h)

	case "FontFace":
		// Non-visual declarative font loader element
		return sk.spacer(0)
	}

	return sk.spacer(0)
}

@(private = "file")
render_template_slot :: proc(pass: ^Render_Pass, tpl_id: bridge.Node_ID, depth: int) -> sk.View {
	tpl, ok := bridge.node_store_get(pass.store, tpl_id)
	if !ok { return sk.spacer(0) }
	kids := render_children_slice(pass, tpl, depth)
	if len(kids) == 0 { return sk.spacer(0) }
	if len(kids) == 1 { return kids[0] }
	return sk.col(..kids, spacing = 8, cross_align = .Stretch)
}

@(private = "file")
make_adaptive_text :: proc(r: ^sk.Renderer, txt: string, color: sk.Color, size: f32, font: sk.Font, limit_w: f32) -> sk.View {
	mw: f32 = 0
	if limit_w > 0 {
		if r != nil {
			nat_w, _ := sk.measure_text(r, txt, size, font)
			if nat_w > limit_w { mw = limit_w }
		} else if f32(len(txt)) * size * 0.56 > limit_w {
			mw = limit_w
		}
	}
	return sk.text(txt, color, size = size, font = font, max_width = mw)
}

@(private = "file")
wrap_border_if_needed :: proc(v: sk.View, style: ^Resolved_Style, th: ^sk.Theme) -> sk.View {
	if !style.has_border || style.border_width <= 0 {
		return v
	}
	rad := style.radius if style.has_radius else th.radius.md
	return sk.col(v, padding = style.border_width, bg = style.border_color, radius = rad + style.border_width, cross_align = .Stretch)
}

@(private = "file")
parse_iso_date :: proc(raw: string) -> sk.Date {
	parts := strings.split(strings.trim_space(raw), "-", context.temp_allocator)
	if len(parts) != 3 { return {} }
	y, ok1 := strconv.parse_int(parts[0])
	m, ok2 := strconv.parse_int(parts[1])
	d, ok3 := strconv.parse_int(parts[2])
	if !ok1 || !ok2 || !ok3 { return {} }
	return sk.Date{year = y, month = m, day = d}
}

@(private = "file")
parse_iso_time :: proc(raw: string) -> sk.Time {
	parts := strings.split(strings.trim_space(raw), ":", context.temp_allocator)
	if len(parts) < 2 { return {} }
	h, ok1 := strconv.parse_int(parts[0])
	m, ok2 := strconv.parse_int(parts[1])
	if !ok1 || !ok2 { return {} }
	return sk.Time{hour = clamp(h, 0, 23), minute = clamp(m, 0, 59)}
}
