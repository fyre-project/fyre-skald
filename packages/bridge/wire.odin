package fyre_bridge

import "core:encoding/endian"
import "core:strings"
import "core:unicode/utf8"

WIRE_MAGIC                  :: u32(0x46595201) // LE bytes: 01 52 59 46
MAX_TREE_NODES              :: 500_000
MAX_COMMIT_OPS              :: 100_000
MAX_LIST_ITEMS              :: 500_000
MAX_STRING_BYTES            :: 32 * 1024 * 1024
MAX_FRAME_BYTES             :: 64 * 1024 * 1024
MIN_SUBTREE_NODE_WIRE_BYTES :: 31

Wire_Error :: enum {
	None = 0,
	Unexpected_EOF,
	Invalid_Magic,
	Invalid_Tag,
	Invalid_UTF8,
	Trailing_Bytes,
	Limit_Exceeded,
	Duplicate_Node_ID,
}

Wire_Encoder :: struct {
	buf: [dynamic]u8,
}

wire_encoder_init :: proc(allocator := context.allocator) -> Wire_Encoder {
	return Wire_Encoder{buf = make([dynamic]u8, 0, 256, allocator)}
}

wire_encoder_destroy :: proc(e: ^Wire_Encoder) {
	delete(e.buf)
}

wire_write_u8 :: proc(e: ^Wire_Encoder, v: u8) {
	append(&e.buf, v)
}

wire_write_bool :: proc(e: ^Wire_Encoder, v: bool) {
	append(&e.buf, 1 if v else 0)
}

wire_write_u16 :: proc(e: ^Wire_Encoder, v: u16) {
	b: [2]u8
	endian.put_u16(b[:], .Little, v)
	append(&e.buf, ..b[:])
}

wire_write_u32 :: proc(e: ^Wire_Encoder, v: u32) {
	b: [4]u8
	endian.put_u32(b[:], .Little, v)
	append(&e.buf, ..b[:])
}

wire_write_i32 :: proc(e: ^Wire_Encoder, v: i32) {
	b: [4]u8
	endian.put_i32(b[:], .Little, v)
	append(&e.buf, ..b[:])
}

wire_write_u64 :: proc(e: ^Wire_Encoder, v: u64) {
	b: [8]u8
	endian.put_u64(b[:], .Little, v)
	append(&e.buf, ..b[:])
}

wire_write_i64 :: proc(e: ^Wire_Encoder, v: i64) {
	b: [8]u8
	endian.put_i64(b[:], .Little, v)
	append(&e.buf, ..b[:])
}

wire_write_f64 :: proc(e: ^Wire_Encoder, v: f64) {
	wire_write_u64(e, transmute(u64)v)
}

wire_write_bytes :: proc(e: ^Wire_Encoder, b: []u8) {
	wire_write_u32(e, u32(len(b)))
	if len(b) > 0 {
		append(&e.buf, ..b)
	}
}

wire_write_str :: proc(e: ^Wire_Encoder, s: string) {
	wire_write_u32(e, u32(len(s)))
	if len(s) > 0 {
		append(&e.buf, ..(transmute([]u8)s))
	}
}

wire_write_opt_str :: proc(e: ^Wire_Encoder, s: Maybe(string)) {
	if v, ok := s.?; ok {
		wire_write_u8(e, 1)
		wire_write_str(e, v)
	} else {
		wire_write_u8(e, 0)
	}
}

wire_write_opt_bytes :: proc(e: ^Wire_Encoder, b: Maybe([]u8)) {
	if v, ok := b.?; ok {
		wire_write_u8(e, 1)
		wire_write_bytes(e, v)
	} else {
		wire_write_u8(e, 0)
	}
}

wire_write_opt_u64 :: proc(e: ^Wire_Encoder, v: Maybe(u64)) {
	if val, ok := v.?; ok {
		wire_write_u8(e, 1)
		wire_write_u64(e, val)
	} else {
		wire_write_u8(e, 0)
	}
}

wire_write_opt_i32 :: proc(e: ^Wire_Encoder, v: Maybe(i32)) {
	if val, ok := v.?; ok {
		wire_write_u8(e, 1)
		wire_write_i32(e, val)
	} else {
		wire_write_u8(e, 0)
	}
}

wire_write_opt_f64 :: proc(e: ^Wire_Encoder, v: Maybe(f64)) {
	if val, ok := v.?; ok {
		wire_write_u8(e, 1)
		wire_write_f64(e, val)
	} else {
		wire_write_u8(e, 0)
	}
}

wire_write_str_list :: proc(e: ^Wire_Encoder, items: []string) {
	wire_write_u32(e, u32(len(items)))
	for s in items {
		wire_write_str(e, s)
	}
}

wire_write_opt_str_list :: proc(e: ^Wire_Encoder, present: bool, items: []string) {
	if present {
		wire_write_u8(e, 1)
		wire_write_str_list(e, items)
	} else {
		wire_write_u8(e, 0)
	}
}

wire_write_kv_list :: proc(e: ^Wire_Encoder, items: []Key_Value) {
	wire_write_u32(e, u32(len(items)))
	for kv in items {
		wire_write_str(e, kv.key)
		wire_write_str(e, kv.value)
	}
}

wire_write_control_state :: proc(e: ^Wire_Encoder, cs: Control_State) {
	wire_write_u8(e, control_state_tag(cs))
	switch v in cs {
	case Control_State_None:
	case Control_State_Text:
		wire_write_str(e, v.value)
		wire_write_opt_i32(e, v.selection_start)
		wire_write_opt_i32(e, v.selection_end)
	case Control_State_Checked:
		wire_write_bool(e, v.value)
	case Control_State_Selection:
		wire_write_str_list(e, v.values)
	case Control_State_Numeric:
		wire_write_f64(e, v.value)
		wire_write_opt_f64(e, v.min)
		wire_write_opt_f64(e, v.max)
		wire_write_opt_f64(e, v.step)
	case Control_State_Date:
		wire_write_str(e, v.iso8601)
	case Control_State_Multi_Date:
		wire_write_str_list(e, v.iso8601_values)
	case Control_State_Color:
		wire_write_str(e, v.css_value)
	}
}

// Iterative pre-order SubtreeNode encoder with O(N) DAG/duplicate-ID rejection (`SPEC.md` §4.4).
wire_write_subtree_node :: proc(e: ^Wire_Encoder, root: ^Subtree_Node, allocator := context.allocator) -> Wire_Error {
	seen := make(map[Node_ID]struct{}, 32, allocator)
	defer delete(seen)
	stack := make([dynamic]^Subtree_Node, 0, 32, allocator)
	defer delete(stack)

	append(&stack, root)
	for len(stack) > 0 {
		node := pop(&stack)
		if node.id in seen {
			return .Duplicate_Node_ID
		}
		if len(seen) >= MAX_TREE_NODES {
			return .Limit_Exceeded
		}
		seen[node.id] = {}

		wire_write_u64(e, node.id)
		wire_write_u8(e, u8(node.kind))
		wire_write_str(e, node.tag_name)
		wire_write_str(e, node.text_value)
		wire_write_kv_list(e, node.attributes)
		wire_write_control_state(e, node.control_state)
		wire_write_u32(e, node.interaction_states)
		wire_write_opt_str_list(e, node.has_resolved_styles, node.resolved_style_statements)
		wire_write_u32(e, u32(len(node.children)))

		for i := len(node.children) - 1; i >= 0; i -= 1 {
			append(&stack, &node.children[i])
		}
	}
	return .None
}

wire_write_render_op :: proc(e: ^Wire_Encoder, op: ^Render_Op, allocator := context.allocator) -> Wire_Error {
	switch &v in op {
	case Render_Op_Reset_Document:
		wire_write_u8(e, 0)
		return wire_write_subtree_node(e, &v.root, allocator)
	case Render_Op_Insert_Subtree:
		wire_write_u8(e, 1)
		wire_write_u64(e, v.parent_id)
		wire_write_opt_u64(e, v.previous_sibling_id)
		return wire_write_subtree_node(e, &v.node, allocator)
	case Render_Op_Remove_Node:
		wire_write_u8(e, 2)
		wire_write_u64(e, v.node_id)
	case Render_Op_Set_Attribute:
		wire_write_u8(e, 3)
		wire_write_u64(e, v.node_id)
		wire_write_str(e, v.name)
		wire_write_str(e, v.value)
	case Render_Op_Remove_Attribute:
		wire_write_u8(e, 4)
		wire_write_u64(e, v.node_id)
		wire_write_str(e, v.name)
	case Render_Op_Set_Text:
		wire_write_u8(e, 5)
		wire_write_u64(e, v.node_id)
		wire_write_str(e, v.text)
	case Render_Op_Set_Control_State:
		wire_write_u8(e, 6)
		wire_write_u64(e, v.node_id)
		wire_write_control_state(e, v.state)
		wire_write_u64(e, v.acknowledged_edit_revision)
	case Render_Op_Set_Focus:
		wire_write_u8(e, 7)
		wire_write_opt_u64(e, v.node_id)
	case Render_Op_Set_Interaction_States:
		wire_write_u8(e, 8)
		wire_write_u64(e, v.node_id)
		wire_write_u32(e, v.states)
	case Render_Op_Scroll_To:
		wire_write_u8(e, 9)
		wire_write_u64(e, v.node_id)
		wire_write_f64(e, v.x)
		wire_write_f64(e, v.y)
		wire_write_bool(e, v.animated)
	case Render_Op_Scroll_Into_View:
		wire_write_u8(e, 10)
		wire_write_u64(e, v.node_id)
		wire_write_u8(e, u8(v.anchor))
		wire_write_bool(e, v.animated)
	case Render_Op_Set_Resolved_Styles:
		wire_write_u8(e, 11)
		wire_write_u64(e, v.node_id)
		wire_write_opt_str_list(e, v.has_statements, v.statements)
	case Render_Op_Set_Interned_Styles:
		wire_write_u8(e, 12)
		wire_write_u64(e, v.node_id)
		wire_write_u32(e, u32(len(v.indices)))
		for idx in v.indices {
			wire_write_u32(e, idx)
		}
	}
	return .None
}

wire_write_render_ops :: proc(e: ^Wire_Encoder, ops: []Render_Op, allocator := context.allocator) -> Wire_Error {
	wire_write_u32(e, u32(len(ops)))
	for &op in ops {
		if err := wire_write_render_op(e, &op, allocator); err != .None {
			return err
		}
	}
	return .None
}

wire_write_render_commit :: proc(e: ^Wire_Encoder, commit: ^Render_Commit, allocator := context.allocator) -> Wire_Error {
	wire_write_u32(e, WIRE_MAGIC)
	wire_write_u64(e, commit.tab_id)
	wire_write_u64(e, commit.sequence)
	wire_write_u64(e, commit.timestamp_ns)
	wire_write_str_list(e, commit.style_table)
	return wire_write_render_ops(e, commit.ops, allocator)
}

wire_write_input_event :: proc(e: ^Wire_Encoder, ev: Input_Event) {
	switch v in ev {
	case Input_Activate:
		wire_write_u8(e, 0)
		wire_write_u64(e, v.node_id)
	case Input_Edit_Control:
		wire_write_u8(e, 1)
		wire_write_u64(e, v.node_id)
		wire_write_control_state(e, v.state)
		wire_write_u64(e, v.edit_revision)
	case Input_Key:
		wire_write_u8(e, 2)
		wire_write_opt_u64(e, v.node_id)
		wire_write_str(e, v.key)
		wire_write_str(e, v.code)
		wire_write_bool(e, v.is_down)
		wire_write_u32(e, v.modifiers)
	case Input_IME:
		wire_write_u8(e, 3)
		wire_write_u64(e, v.node_id)
		wire_write_u8(e, u8(v.phase))
		wire_write_str(e, v.text)
	case Input_Focus:
		wire_write_u8(e, 4)
		wire_write_opt_u64(e, v.node_id)
	case Input_Hover:
		wire_write_u8(e, 5)
		wire_write_u64(e, v.node_id)
		wire_write_bool(e, v.is_hovering)
	case Input_Custom_Event:
		wire_write_u8(e, 6)
		wire_write_u64(e, v.node_id)
		wire_write_str(e, v.name)
		wire_write_opt_str(e, v.detail_json)
	}
}

wire_write_navigation_event :: proc(e: ^Wire_Encoder, ev: Navigation_Event) {
	wire_write_u64(e, ev.tab_id)
	wire_write_u8(e, u8(ev.kind))
	wire_write_str(e, ev.url)
	wire_write_opt_str(e, ev.title)
	wire_write_i32(e, ev.entry_index)
	wire_write_str(e, ev.entry_key)
	wire_write_u8(e, u8(ev.presentation_hint))
}

wire_write_navigation_failure :: proc(e: ^Wire_Encoder, f: Navigation_Failure) {
	wire_write_u64(e, f.tab_id)
	wire_write_str(e, f.url)
	wire_write_str(e, f.message)
	wire_write_opt_i32(e, f.status_code)
	wire_write_bool(e, f.is_offline)
}

wire_write_connection_state :: proc(e: ^Wire_Encoder, cs: Connection_State) {
	wire_write_u8(e, u8(cs.tag))
	#partial switch cs.tag {
	case .Disconnected:
		wire_write_opt_str(e, cs.reason)
	case .Error:
		if f, ok := cs.failure.?; ok {
			wire_write_navigation_failure(e, f)
		} else {
			wire_write_navigation_failure(e, {})
		}
	}
}

wire_write_dialog_request :: proc(e: ^Wire_Encoder, req: Dialog_Request) {
	wire_write_u64(e, req.id)
	wire_write_u64(e, req.tab_id)
	wire_write_u8(e, u8(req.kind))
	wire_write_str(e, req.message)
	wire_write_str(e, req.default_text)
}

wire_write_dialog_response :: proc(e: ^Wire_Encoder, resp: Dialog_Response) {
	wire_write_bool(e, resp.accepted)
	wire_write_opt_str(e, resp.text)
}

wire_write_font_face_payload :: proc(e: ^Wire_Encoder, ff: Font_Face_Payload) {
	wire_write_u64(e, ff.node_id)
	wire_write_str(e, ff.family)
	wire_write_u16(e, ff.weight)
	wire_write_u8(e, u8(ff.style))
	wire_write_u8(e, u8(ff.display))
	wire_write_opt_str(e, ff.src_url)
	wire_write_opt_bytes(e, ff.font_bytes)
}

wire_write_client_profile :: proc(e: ^Wire_Encoder, p: Client_Profile) {
	wire_write_str(e, p.dialect)
	wire_write_str(e, p.media_type)
	wire_write_kv_list(e, p.params)
}

wire_write_dialect_capabilities :: proc(e: ^Wire_Encoder, caps: Dialect_Capabilities) {
	wire_write_str(e, caps.dialect)
	wire_write_str_list(e, caps.supported_elements)
	wire_write_str_list(e, caps.supported_modifiers)
	wire_write_bool(e, caps.has_signature_probe)
}

wire_write_css_env :: proc(e: ^Wire_Encoder, env: CSS_Env) {
	wire_write_f64(e, env.safe_area_top)
	wire_write_f64(e, env.safe_area_right)
	wire_write_f64(e, env.safe_area_bottom)
	wire_write_f64(e, env.safe_area_left)
	wire_write_f64(e, env.keyboard_height)
}

wire_write_user_preferences :: proc(e: ^Wire_Encoder, prefs: User_Preferences) {
	wire_write_u8(e, u8(prefs.color_scheme))
	wire_write_bool(e, prefs.reduced_motion)
	wire_write_bool(e, prefs.high_contrast)
}

wire_write_reachability :: proc(e: ^Wire_Encoder, r: Reachability_State) {
	wire_write_bool(e, r.is_connected)
	wire_write_bool(e, r.is_expensive)
	wire_write_bool(e, r.is_constrained)
	wire_write_str(e, r.interface_kind)
}

wire_write_element_definition_spec :: proc(e: ^Wire_Encoder, el: Element_Definition_Spec) {
	wire_write_str(e, el.tag_name)
	wire_write_str_list(e, el.observed_attributes)
	wire_write_bool(e, el.form_associated)
	wire_write_u8(e, u8(el.control_state_schema))
	wire_write_str(e, el.default_aria_role)
	wire_write_str_list(e, el.template_slots)
	wire_write_bool(e, el.context_specific_modifiers)
	wire_write_str_list(e, el.js_properties)
	wire_write_str_list(e, el.js_methods)
	wire_write_str_list(e, el.dispatched_events)
}

wire_write_dialect_manifest :: proc(e: ^Wire_Encoder, m: Dialect_Manifest) {
	wire_write_u32(e, WIRE_MAGIC)
	wire_write_str(e, m.dialect)
	wire_write_str(e, m.content_type)
	wire_write_str(e, m.vss_media_type)
	wire_write_u32(e, u32(len(m.elements)))
	for el in m.elements {
		wire_write_element_definition_spec(e, el)
	}
	wire_write_str_list(e, m.modifiers)
	wire_write_str_list(e, m.native_functions)
	wire_write_str_list(e, m.capability_ids)
}

wire_write_devtools_options :: proc(e: ^Wire_Encoder, opts: DevTools_Options) {
	wire_write_bool(e, opts.enabled)
	wire_write_str(e, opts.host)
	wire_write_u16(e, opts.port)
	wire_write_bool(e, opts.enable_mcp)
	wire_write_u16(e, opts.mcp_port)
}

wire_write_vss_resolve_request :: proc(e: ^Wire_Encoder, req: ^VSS_Resolve_Request, allocator := context.allocator) -> Wire_Error {
	wire_write_u32(e, WIRE_MAGIC)
	if err := wire_write_subtree_node(e, &req.root, allocator); err != .None {
		return err
	}
	wire_write_u32(e, u32(len(req.stylesheets)))
	for s in req.stylesheets {
		wire_write_str(e, s.url)
		wire_write_opt_str(e, s.content_type)
		wire_write_str(e, s.body)
	}
	wire_write_u32(e, u32(len(req.registry)))
	for key, s in req.registry {
		wire_write_str(e, key)
		wire_write_str(e, s.url)
		wire_write_opt_str(e, s.content_type)
		wire_write_str(e, s.body)
	}
	wire_write_u32(e, u32(len(req.inline_blocks)))
	for b in req.inline_blocks {
		wire_write_opt_str(e, b.media_type)
		wire_write_str(e, b.body)
	}
	wire_write_f64(e, req.env.viewport_width)
	wire_write_f64(e, req.env.viewport_height)
	wire_write_f64(e, req.env.scale_factor)
	wire_write_u8(e, u8(req.env.color_scheme))
	wire_write_bool(e, req.env.reduced_motion)
	wire_write_bool(e, req.env.high_contrast)
	if prof, ok := req.env.profile.?; ok {
		wire_write_u8(e, 1)
		wire_write_client_profile(e, prof)
	} else {
		wire_write_u8(e, 0)
	}
	wire_write_dialect_capabilities(e, req.capabilities)
	return .None
}

// ============================================================================
// Strict Iterative FYRE_WIRE_V1 Decoder
// ============================================================================

Wire_Decoder :: struct {
	data:       []u8,
	pos:        int,
	nodes_used: int,
	ops_used:   int,
}

wire_decoder_init :: proc(data: []u8) -> Wire_Decoder {
	return Wire_Decoder{data = data}
}

wire_remaining :: proc(d: ^Wire_Decoder) -> int {
	return len(d.data) - d.pos
}

wire_check_frame_budget :: proc(d: ^Wire_Decoder) -> Wire_Error {
	if len(d.data) > MAX_FRAME_BYTES {
		return .Limit_Exceeded
	}
	return .None
}

wire_check_list_prealloc :: proc(d: ^Wire_Decoder, count: u64, max_items: int, min_item_bytes: int) -> Wire_Error {
	if count > u64(max_items) {
		return .Limit_Exceeded
	}
	if min_item_bytes > 0 {
		rem := u64(wire_remaining(d))
		// Overflow-safe check: count * min_item_bytes > rem
		if count > rem / u64(min_item_bytes) {
			return .Unexpected_EOF
		}
	}
	return .None
}

wire_read_u8 :: proc(d: ^Wire_Decoder) -> (u8, Wire_Error) {
	if wire_remaining(d) < 1 { return 0, .Unexpected_EOF }
	v := d.data[d.pos]
	d.pos += 1
	return v, .None
}

wire_read_bool :: proc(d: ^Wire_Decoder) -> (bool, Wire_Error) {
	v, err := wire_read_u8(d)
	return v != 0, err
}

wire_read_u16 :: proc(d: ^Wire_Decoder) -> (u16, Wire_Error) {
	if wire_remaining(d) < 2 { return 0, .Unexpected_EOF }
	v, ok := endian.get_u16(d.data[d.pos:d.pos + 2], .Little)
	if !ok { return 0, .Unexpected_EOF }
	d.pos += 2
	return v, .None
}

wire_read_u32 :: proc(d: ^Wire_Decoder) -> (u32, Wire_Error) {
	if wire_remaining(d) < 4 { return 0, .Unexpected_EOF }
	v, ok := endian.get_u32(d.data[d.pos:d.pos + 4], .Little)
	if !ok { return 0, .Unexpected_EOF }
	d.pos += 4
	return v, .None
}

wire_read_i32 :: proc(d: ^Wire_Decoder) -> (i32, Wire_Error) {
	if wire_remaining(d) < 4 { return 0, .Unexpected_EOF }
	v, ok := endian.get_i32(d.data[d.pos:d.pos + 4], .Little)
	if !ok { return 0, .Unexpected_EOF }
	d.pos += 4
	return v, .None
}

wire_read_u64 :: proc(d: ^Wire_Decoder) -> (u64, Wire_Error) {
	if wire_remaining(d) < 8 { return 0, .Unexpected_EOF }
	v, ok := endian.get_u64(d.data[d.pos:d.pos + 8], .Little)
	if !ok { return 0, .Unexpected_EOF }
	d.pos += 8
	return v, .None
}

wire_read_f64 :: proc(d: ^Wire_Decoder) -> (f64, Wire_Error) {
	bits, err := wire_read_u64(d)
	if err != .None { return 0, err }
	return transmute(f64)bits, .None
}

wire_read_bytes_borrowed :: proc(d: ^Wire_Decoder) -> ([]u8, Wire_Error) {
	length, err := wire_read_u32(d)
	if err != .None { return nil, err }
	if u64(length) > MAX_STRING_BYTES { return nil, .Limit_Exceeded }
	if int(length) > wire_remaining(d) { return nil, .Unexpected_EOF }
	slice := d.data[d.pos:d.pos + int(length)]
	d.pos += int(length)
	return slice, .None
}

wire_read_opt_bytes_owned :: proc(d: ^Wire_Decoder, allocator := context.allocator) -> (Maybe([]u8), Wire_Error) {
	present, err := wire_read_u8(d)
	if err != .None { return nil, err }
	if present == 0 { return nil, .None }
	raw, berr := wire_read_bytes_borrowed(d)
	if berr != .None { return nil, berr }
	out := make([]u8, len(raw), allocator)
	copy(out, raw)
	return out, .None
}

wire_read_str_borrowed :: proc(d: ^Wire_Decoder) -> (string, Wire_Error) {
	raw, err := wire_read_bytes_borrowed(d)
	if err != .None { return "", err }
	s := string(raw)
	if !utf8.valid_string(s) {
		return "", .Invalid_UTF8
	}
	return s, .None
}

wire_read_str_owned :: proc(d: ^Wire_Decoder, allocator := context.allocator) -> (string, Wire_Error) {
	s, err := wire_read_str_borrowed(d)
	if err != .None { return "", err }
	if len(s) == 0 { return "", .None }
	return strings.clone(s, allocator), .None
}

wire_read_opt_str_owned :: proc(d: ^Wire_Decoder, allocator := context.allocator) -> (Maybe(string), Wire_Error) {
	present, err := wire_read_u8(d)
	if err != .None { return nil, err }
	if present == 0 { return nil, .None }
	s, serr := wire_read_str_owned(d, allocator)
	if serr != .None { return nil, serr }
	return s, .None
}

wire_read_opt_u64 :: proc(d: ^Wire_Decoder) -> (Maybe(u64), Wire_Error) {
	present, err := wire_read_u8(d)
	if err != .None { return nil, err }
	if present == 0 { return nil, .None }
	v, verr := wire_read_u64(d)
	if verr != .None { return nil, verr }
	return v, .None
}

wire_read_opt_i32 :: proc(d: ^Wire_Decoder) -> (Maybe(i32), Wire_Error) {
	present, err := wire_read_u8(d)
	if err != .None { return nil, err }
	if present == 0 { return nil, .None }
	v, verr := wire_read_i32(d)
	if verr != .None { return nil, verr }
	return v, .None
}

wire_read_opt_f64 :: proc(d: ^Wire_Decoder) -> (Maybe(f64), Wire_Error) {
	present, err := wire_read_u8(d)
	if err != .None { return nil, err }
	if present == 0 { return nil, .None }
	v, verr := wire_read_f64(d)
	if verr != .None { return nil, verr }
	return v, .None
}

wire_read_str_list_owned :: proc(d: ^Wire_Decoder, allocator := context.allocator) -> ([]string, Wire_Error) {
	count, err := wire_read_u32(d)
	if err != .None { return nil, err }
	if cerr := wire_check_list_prealloc(d, u64(count), MAX_LIST_ITEMS, 4); cerr != .None {
		return nil, cerr
	}
	if count == 0 { return nil, .None }
	out := make([]string, int(count), allocator)
	for i in 0 ..< int(count) {
		s, serr := wire_read_str_owned(d, allocator)
		if serr != .None {
			for j in 0 ..< i { delete(out[j], allocator) }
			delete(out, allocator)
			return nil, serr
		}
		out[i] = s
	}
	return out, .None
}

wire_read_opt_str_list_owned :: proc(d: ^Wire_Decoder, allocator := context.allocator) -> (bool, []string, Wire_Error) {
	present, err := wire_read_u8(d)
	if err != .None { return false, nil, err }
	if present == 0 { return false, nil, .None }
	list, lerr := wire_read_str_list_owned(d, allocator)
	if lerr != .None { return false, nil, lerr }
	return true, list, .None
}

wire_read_kv_list_owned :: proc(d: ^Wire_Decoder, allocator := context.allocator) -> ([]Key_Value, Wire_Error) {
	count, err := wire_read_u32(d)
	if err != .None { return nil, err }
	if cerr := wire_check_list_prealloc(d, u64(count), MAX_LIST_ITEMS, 8); cerr != .None {
		return nil, cerr
	}
	if count == 0 { return nil, .None }
	out := make([]Key_Value, int(count), allocator)
	for i in 0 ..< int(count) {
		k, kerr := wire_read_str_owned(d, allocator)
		if kerr != .None {
			for j in 0 ..< i { delete(out[j].key, allocator); delete(out[j].value, allocator) }
			delete(out, allocator)
			return nil, kerr
		}
		v, verr := wire_read_str_owned(d, allocator)
		if verr != .None {
			delete(k, allocator)
			for j in 0 ..< i { delete(out[j].key, allocator); delete(out[j].value, allocator) }
			delete(out, allocator)
			return nil, verr
		}
		out[i] = Key_Value{key = k, value = v}
	}
	return out, .None
}

wire_read_control_state :: proc(d: ^Wire_Decoder, allocator := context.allocator) -> (Control_State, Wire_Error) {
	tag, err := wire_read_u8(d)
	if err != .None { return Control_State_None{}, err }
	switch tag {
	case 0:
		return Control_State_None{}, .None
	case 1:
		val, verr := wire_read_str_owned(d, allocator)
		if verr != .None { return Control_State_None{}, verr }
		s0, e0 := wire_read_opt_i32(d)
		if e0 != .None { delete(val, allocator); return Control_State_None{}, e0 }
		s1, e1 := wire_read_opt_i32(d)
		if e1 != .None { delete(val, allocator); return Control_State_None{}, e1 }
		return Control_State_Text{value = val, selection_start = s0, selection_end = s1}, .None
	case 2:
		b, berr := wire_read_bool(d)
		if berr != .None { return Control_State_None{}, berr }
		return Control_State_Checked{value = b}, .None
	case 3:
		items, ierr := wire_read_str_list_owned(d, allocator)
		if ierr != .None { return Control_State_None{}, ierr }
		return Control_State_Selection{values = items}, .None
	case 4:
		val, verr := wire_read_f64(d)
		if verr != .None { return Control_State_None{}, verr }
		mn, e0 := wire_read_opt_f64(d)
		if e0 != .None { return Control_State_None{}, e0 }
		mx, e1 := wire_read_opt_f64(d)
		if e1 != .None { return Control_State_None{}, e1 }
		st, e2 := wire_read_opt_f64(d)
		if e2 != .None { return Control_State_None{}, e2 }
		return Control_State_Numeric{value = val, min = mn, max = mx, step = st}, .None
	case 5:
		iso, ierr := wire_read_str_owned(d, allocator)
		if ierr != .None { return Control_State_None{}, ierr }
		return Control_State_Date{iso8601 = iso}, .None
	case 6:
		items, ierr := wire_read_str_list_owned(d, allocator)
		if ierr != .None { return Control_State_None{}, ierr }
		return Control_State_Multi_Date{iso8601_values = items}, .None
	case 7:
		css, cerr := wire_read_str_owned(d, allocator)
		if cerr != .None { return Control_State_None{}, cerr }
		return Control_State_Color{css_value = css}, .None
	case:
		return Control_State_None{}, .Invalid_Tag
	}
}

// Iterative pre-order SubtreeNode decoder — zero recursion, safe at 2,000+ depth,
// enforces pre-allocation remaining-byte bounds and commit-wide 500,000 node budget.
wire_read_subtree_node :: proc(d: ^Wire_Decoder, allocator := context.allocator) -> (Subtree_Node, Wire_Error) {
	if err := wire_check_frame_budget(d); err != .None {
		return {}, err
	}
	Frame :: struct {
		node:              Subtree_Node,
		children_expected: int,
		children_buf:      []Subtree_Node,
		children_filled:   int,
	}
	stack := make([dynamic]Frame, 0, 16, allocator)
	cleanup_stack :: proc(stack: ^[dynamic]Frame, allocator := context.allocator) {
		for &f in stack {
			subtree_node_destroy(&f.node, allocator)
			for i in 0 ..< f.children_filled {
				subtree_node_destroy(&f.children_buf[i], allocator)
			}
			delete(f.children_buf, allocator)
		}
		delete(stack^)
	}

	pending_children := 0

	for {
		if len(stack) > 0 && pending_children > 0 {
			pending_children -= 1
		}
		if d.nodes_used >= MAX_TREE_NODES {
			cleanup_stack(&stack, allocator)
			return {}, .Limit_Exceeded
		}
		d.nodes_used += 1

		id, id_err := wire_read_u64(d)
		if id_err != .None { cleanup_stack(&stack, allocator); return {}, id_err }

		kind_raw, k_err := wire_read_u8(d)
		if k_err != .None { cleanup_stack(&stack, allocator); return {}, k_err }
		if kind_raw > 6 { cleanup_stack(&stack, allocator); return {}, .Invalid_Tag }

		node := Subtree_Node{id = id, kind = Node_Kind(kind_raw)}

		err: Wire_Error
		if node.tag_name, err = wire_read_str_owned(d, allocator); err != .None {
			subtree_node_destroy(&node, allocator); cleanup_stack(&stack, allocator); return {}, err
		}
		if node.text_value, err = wire_read_str_owned(d, allocator); err != .None {
			subtree_node_destroy(&node, allocator); cleanup_stack(&stack, allocator); return {}, err
		}
		if node.attributes, err = wire_read_kv_list_owned(d, allocator); err != .None {
			subtree_node_destroy(&node, allocator); cleanup_stack(&stack, allocator); return {}, err
		}
		if node.control_state, err = wire_read_control_state(d, allocator); err != .None {
			subtree_node_destroy(&node, allocator); cleanup_stack(&stack, allocator); return {}, err
		}
		if node.interaction_states, err = wire_read_u32(d); err != .None {
			subtree_node_destroy(&node, allocator); cleanup_stack(&stack, allocator); return {}, err
		}
		if node.has_resolved_styles, node.resolved_style_statements, err = wire_read_opt_str_list_owned(d, allocator); err != .None {
			subtree_node_destroy(&node, allocator); cleanup_stack(&stack, allocator); return {}, err
		}

		child_count, cc_err := wire_read_u32(d)
		if cc_err != .None {
			subtree_node_destroy(&node, allocator); cleanup_stack(&stack, allocator); return {}, cc_err
		}
		if child_count > 0 {
			next_pending := u64(pending_children) + u64(child_count)
			rem_nodes := MAX_TREE_NODES - d.nodes_used
			if perr := wire_check_list_prealloc(d, next_pending, rem_nodes, MIN_SUBTREE_NODE_WIRE_BYTES); perr != .None {
				subtree_node_destroy(&node, allocator); cleanup_stack(&stack, allocator); return {}, perr
			}
			pending_children = int(next_pending)
			cbuf := make([]Subtree_Node, int(child_count), allocator)
			append(&stack, Frame{
				node              = node,
				children_expected = int(child_count),
				children_buf      = cbuf,
				children_filled   = 0,
			})
			continue
		}

		completed := node
		done := true
		for len(stack) > 0 {
			top := &stack[len(stack) - 1]
			top.children_buf[top.children_filled] = completed
			top.children_filled += 1
			if top.children_filled < top.children_expected {
				done = false
				break
			}
			finished := pop(&stack)
			completed = finished.node
			completed.children = finished.children_buf
		}
		if done {
			delete(stack)
			return completed, .None
		}
	}
}

wire_read_render_op :: proc(d: ^Wire_Decoder, allocator := context.allocator) -> (Render_Op, Wire_Error) {
	tag, err := wire_read_u8(d)
	if err != .None { return nil, err }
	switch tag {
	case 0:
		root, rerr := wire_read_subtree_node(d, allocator)
		if rerr != .None { return nil, rerr }
		return Render_Op_Reset_Document{root = root}, .None
	case 1:
		pid, e0 := wire_read_u64(d)
		if e0 != .None { return nil, e0 }
		psib, e1 := wire_read_opt_u64(d)
		if e1 != .None { return nil, e1 }
		node, e2 := wire_read_subtree_node(d, allocator)
		if e2 != .None { return nil, e2 }
		return Render_Op_Insert_Subtree{parent_id = pid, previous_sibling_id = psib, node = node}, .None
	case 2:
		nid, e0 := wire_read_u64(d)
		if e0 != .None { return nil, e0 }
		return Render_Op_Remove_Node{node_id = nid}, .None
	case 3:
		nid, e0 := wire_read_u64(d)
		if e0 != .None { return nil, e0 }
		name, e1 := wire_read_str_owned(d, allocator)
		if e1 != .None { return nil, e1 }
		val, e2 := wire_read_str_owned(d, allocator)
		if e2 != .None { delete(name, allocator); return nil, e2 }
		return Render_Op_Set_Attribute{node_id = nid, name = name, value = val}, .None
	case 4:
		nid, e0 := wire_read_u64(d)
		if e0 != .None { return nil, e0 }
		name, e1 := wire_read_str_owned(d, allocator)
		if e1 != .None { return nil, e1 }
		return Render_Op_Remove_Attribute{node_id = nid, name = name}, .None
	case 5:
		nid, e0 := wire_read_u64(d)
		if e0 != .None { return nil, e0 }
		txt, e1 := wire_read_str_owned(d, allocator)
		if e1 != .None { return nil, e1 }
		return Render_Op_Set_Text{node_id = nid, text = txt}, .None
	case 6:
		nid, e0 := wire_read_u64(d)
		if e0 != .None { return nil, e0 }
		st, e1 := wire_read_control_state(d, allocator)
		if e1 != .None { return nil, e1 }
		ack, e2 := wire_read_u64(d)
		if e2 != .None { control_state_destroy(&st, allocator); return nil, e2 }
		return Render_Op_Set_Control_State{node_id = nid, state = st, acknowledged_edit_revision = ack}, .None
	case 7:
		nid, e0 := wire_read_opt_u64(d)
		if e0 != .None { return nil, e0 }
		return Render_Op_Set_Focus{node_id = nid}, .None
	case 8:
		nid, e0 := wire_read_u64(d)
		if e0 != .None { return nil, e0 }
		st, e1 := wire_read_u32(d)
		if e1 != .None { return nil, e1 }
		return Render_Op_Set_Interaction_States{node_id = nid, states = st}, .None
	case 9:
		nid, e0 := wire_read_u64(d)
		if e0 != .None { return nil, e0 }
		x, e1 := wire_read_f64(d)
		if e1 != .None { return nil, e1 }
		y, e2 := wire_read_f64(d)
		if e2 != .None { return nil, e2 }
		anim, e3 := wire_read_bool(d)
		if e3 != .None { return nil, e3 }
		return Render_Op_Scroll_To{node_id = nid, x = x, y = y, animated = anim}, .None
	case 10:
		nid, e0 := wire_read_u64(d)
		if e0 != .None { return nil, e0 }
		anc, e1 := wire_read_u8(d)
		if e1 != .None { return nil, e1 }
		if anc > 5 { return nil, .Invalid_Tag }
		anim, e2 := wire_read_bool(d)
		if e2 != .None { return nil, e2 }
		return Render_Op_Scroll_Into_View{node_id = nid, anchor = Scroll_Anchor(anc), animated = anim}, .None
	case 11:
		nid, e0 := wire_read_u64(d)
		if e0 != .None { return nil, e0 }
		has, stmts, e1 := wire_read_opt_str_list_owned(d, allocator)
		if e1 != .None { return nil, e1 }
		return Render_Op_Set_Resolved_Styles{node_id = nid, has_statements = has, statements = stmts}, .None
	case 12:
		nid, e0 := wire_read_u64(d)
		if e0 != .None { return nil, e0 }
		count, e1 := wire_read_u32(d)
		if e1 != .None { return nil, e1 }
		if cerr := wire_check_list_prealloc(d, u64(count), MAX_LIST_ITEMS, 4); cerr != .None {
			return nil, cerr
		}
		indices: []u32
		if count > 0 {
			indices = make([]u32, int(count), allocator)
			for i in 0 ..< int(count) {
				v, ierr := wire_read_u32(d)
				if ierr != .None {
					delete(indices, allocator)
					return nil, ierr
				}
				indices[i] = v
			}
		}
		return Render_Op_Set_Interned_Styles{node_id = nid, indices = indices}, .None
	case:
		return nil, .Invalid_Tag
	}
}

wire_read_render_commit :: proc(d: ^Wire_Decoder, allocator := context.allocator) -> (Render_Commit, Wire_Error) {
	if err := wire_check_frame_budget(d); err != .None { return {}, err }
	magic, m_err := wire_read_u32(d)
	if m_err != .None { return {}, m_err }
	if magic != WIRE_MAGIC { return {}, .Invalid_Magic }

	tab_id, e0 := wire_read_u64(d)
	if e0 != .None { return {}, e0 }
	seq, e1 := wire_read_u64(d)
	if e1 != .None { return {}, e1 }
	ts, e2 := wire_read_u64(d)
	if e2 != .None { return {}, e2 }

	style_table, e3 := wire_read_str_list_owned(d, allocator)
	if e3 != .None { return {}, e3 }

	op_count, e4 := wire_read_u32(d)
	if e4 != .None { free_string_slice(style_table, allocator); return {}, e4 }
	if u64(op_count) > MAX_COMMIT_OPS || u64(d.ops_used) + u64(op_count) > MAX_COMMIT_OPS {
		free_string_slice(style_table, allocator)
		return {}, .Limit_Exceeded
	}
	d.ops_used += int(op_count)
	if cerr := wire_check_list_prealloc(d, u64(op_count), MAX_COMMIT_OPS, 2); cerr != .None {
		free_string_slice(style_table, allocator)
		return {}, cerr
	}

	ops: []Render_Op
	if op_count > 0 {
		ops = make([]Render_Op, int(op_count), allocator)
		for i in 0 ..< int(op_count) {
			op, oerr := wire_read_render_op(d, allocator)
			if oerr != .None {
				for j in 0 ..< i { render_op_destroy(&ops[j], allocator) }
				delete(ops, allocator)
				free_string_slice(style_table, allocator)
				return {}, oerr
			}
			ops[i] = op
		}
	}

	if d.pos != len(d.data) {
		for &op in ops { render_op_destroy(&op, allocator) }
		delete(ops, allocator)
		free_string_slice(style_table, allocator)
		return {}, .Trailing_Bytes
	}

	return Render_Commit{
		tab_id       = tab_id,
		sequence     = seq,
		timestamp_ns = ts,
		style_table  = style_table,
		ops          = ops,
	}, .None
}

// Strict InputEvent decoder accepting ONLY tags 0..6 (tag >= 7 rejected as Invalid_Tag).
wire_read_input_event :: proc(d: ^Wire_Decoder, require_exact := true, allocator := context.allocator) -> (Input_Event, Wire_Error) {
	tag, err := wire_read_u8(d)
	if err != .None { return nil, err }
	ev: Input_Event
	switch tag {
	case 0:
		nid, e0 := wire_read_u64(d)
		if e0 != .None { return nil, e0 }
		ev = Input_Activate{node_id = nid}
	case 1:
		nid, e0 := wire_read_u64(d)
		if e0 != .None { return nil, e0 }
		st, e1 := wire_read_control_state(d, allocator)
		if e1 != .None { return nil, e1 }
		rev, e2 := wire_read_u64(d)
		if e2 != .None { control_state_destroy(&st, allocator); return nil, e2 }
		ev = Input_Edit_Control{node_id = nid, state = st, edit_revision = rev}
	case 2:
		nid, e0 := wire_read_opt_u64(d)
		if e0 != .None { return nil, e0 }
		key, e1 := wire_read_str_owned(d, allocator)
		if e1 != .None { return nil, e1 }
		code, e2 := wire_read_str_owned(d, allocator)
		if e2 != .None { delete(key, allocator); return nil, e2 }
		down, e3 := wire_read_bool(d)
		if e3 != .None { delete(key, allocator); delete(code, allocator); return nil, e3 }
		mods, e4 := wire_read_u32(d)
		if e4 != .None { delete(key, allocator); delete(code, allocator); return nil, e4 }
		ev = Input_Key{node_id = nid, key = key, code = code, is_down = down, modifiers = mods}
	case 3:
		nid, e0 := wire_read_u64(d)
		if e0 != .None { return nil, e0 }
		ph, e1 := wire_read_u8(d)
		if e1 != .None { return nil, e1 }
		if ph > 3 { return nil, .Invalid_Tag }
		txt, e2 := wire_read_str_owned(d, allocator)
		if e2 != .None { return nil, e2 }
		ev = Input_IME{node_id = nid, phase = IME_Phase(ph), text = txt}
	case 4:
		nid, e0 := wire_read_opt_u64(d)
		if e0 != .None { return nil, e0 }
		ev = Input_Focus{node_id = nid}
	case 5:
		nid, e0 := wire_read_u64(d)
		if e0 != .None { return nil, e0 }
		hov, e1 := wire_read_bool(d)
		if e1 != .None { return nil, e1 }
		ev = Input_Hover{node_id = nid, is_hovering = hov}
	case 6:
		nid, e0 := wire_read_u64(d)
		if e0 != .None { return nil, e0 }
		name, e1 := wire_read_str_owned(d, allocator)
		if e1 != .None { return nil, e1 }
		det, e2 := wire_read_opt_str_owned(d, allocator)
		if e2 != .None { delete(name, allocator); return nil, e2 }
		ev = Input_Custom_Event{node_id = nid, name = name, detail_json = det}
	case:
		return nil, .Invalid_Tag
	}
	if require_exact && d.pos != len(d.data) {
		input_event_destroy(&ev, allocator)
		return nil, .Trailing_Bytes
	}
	return ev, .None
}

wire_read_navigation_event :: proc(d: ^Wire_Decoder, allocator := context.allocator) -> (Navigation_Event, Wire_Error) {
	tid, e0 := wire_read_u64(d)
	if e0 != .None { return {}, e0 }
	kind_raw, e1 := wire_read_u8(d)
	if e1 != .None { return {}, e1 }
	if kind_raw > 3 { return {}, .Invalid_Tag }
	url, e2 := wire_read_str_owned(d, allocator)
	if e2 != .None { return {}, e2 }
	title, e3 := wire_read_opt_str_owned(d, allocator)
	if e3 != .None { delete(url, allocator); return {}, e3 }
	idx, e4 := wire_read_i32(d)
	if e4 != .None { delete(url, allocator); if t, ok := title.?; ok { delete(t, allocator) }; return {}, e4 }
	ekey, e5 := wire_read_str_owned(d, allocator)
	if e5 != .None { delete(url, allocator); if t, ok := title.?; ok { delete(t, allocator) }; return {}, e5 }
	hint_raw, e6 := wire_read_u8(d)
	if e6 != .None { delete(url, allocator); if t, ok := title.?; ok { delete(t, allocator) }; delete(ekey, allocator); return {}, e6 }
	if hint_raw > 5 { delete(url, allocator); if t, ok := title.?; ok { delete(t, allocator) }; delete(ekey, allocator); return {}, .Invalid_Tag }
	return Navigation_Event{
		tab_id            = tid,
		kind              = Navigation_Kind(kind_raw),
		url               = url,
		title             = title,
		entry_index       = idx,
		entry_key         = ekey,
		presentation_hint = Presentation_Hint(hint_raw),
	}, .None
}

wire_read_navigation_failure :: proc(d: ^Wire_Decoder, allocator := context.allocator) -> (Navigation_Failure, Wire_Error) {
	tid, e0 := wire_read_u64(d)
	if e0 != .None { return {}, e0 }
	url, e1 := wire_read_str_owned(d, allocator)
	if e1 != .None { return {}, e1 }
	msg, e2 := wire_read_str_owned(d, allocator)
	if e2 != .None { delete(url, allocator); return {}, e2 }
	sc, e3 := wire_read_opt_i32(d)
	if e3 != .None { delete(url, allocator); delete(msg, allocator); return {}, e3 }
	off, e4 := wire_read_bool(d)
	if e4 != .None { delete(url, allocator); delete(msg, allocator); return {}, e4 }
	return Navigation_Failure{tab_id = tid, url = url, message = msg, status_code = sc, is_offline = off}, .None
}

wire_read_connection_state :: proc(d: ^Wire_Decoder, allocator := context.allocator) -> (Connection_State, Wire_Error) {
	tag, e0 := wire_read_u8(d)
	if e0 != .None { return {}, e0 }
	if tag > 4 { return {}, .Invalid_Tag }
	cs := Connection_State{tag = Connection_State_Tag(tag)}
	if tag == 3 {
		r, e1 := wire_read_opt_str_owned(d, allocator)
		if e1 != .None { return {}, e1 }
		cs.reason = r
	} else if tag == 4 {
		f, e1 := wire_read_navigation_failure(d, allocator)
		if e1 != .None { return {}, e1 }
		cs.failure = f
	}
	return cs, .None
}

wire_read_dialog_request :: proc(d: ^Wire_Decoder, allocator := context.allocator) -> (Dialog_Request, Wire_Error) {
	id, e0 := wire_read_u64(d)
	if e0 != .None { return {}, e0 }
	tid, e1 := wire_read_u64(d)
	if e1 != .None { return {}, e1 }
	k, e2 := wire_read_u8(d)
	if e2 != .None { return {}, e2 }
	if k > 2 { return {}, .Invalid_Tag }
	msg, e3 := wire_read_str_owned(d, allocator)
	if e3 != .None { return {}, e3 }
	def, e4 := wire_read_str_owned(d, allocator)
	if e4 != .None { delete(msg, allocator); return {}, e4 }
	return Dialog_Request{id = id, tab_id = tid, kind = Dialog_Kind(k), message = msg, default_text = def}, .None
}

wire_read_console_event :: proc(d: ^Wire_Decoder, allocator := context.allocator) -> (Console_Event, Wire_Error) {
	lvl, e0 := wire_read_u8(d)
	if e0 != .None { return {}, e0 }
	if lvl > 4 { return {}, .Invalid_Tag }
	msg, e1 := wire_read_str_owned(d, allocator)
	if e1 != .None { return {}, e1 }
	return Console_Event{level = Console_Level(lvl), message = msg}, .None
}

wire_read_font_face_payload :: proc(d: ^Wire_Decoder, require_exact := true, allocator := context.allocator) -> (Font_Face_Payload, Wire_Error) {
	nid, e0 := wire_read_u64(d)
	if e0 != .None { return {}, e0 }
	fam, e1 := wire_read_str_owned(d, allocator)
	if e1 != .None { return {}, e1 }
	wt, e2 := wire_read_u16(d)
	if e2 != .None { delete(fam, allocator); return {}, e2 }
	st, e3 := wire_read_u8(d)
	if e3 != .None { delete(fam, allocator); return {}, e3 }
	if st > 2 { delete(fam, allocator); return {}, .Invalid_Tag }
	disp, e4 := wire_read_u8(d)
	if e4 != .None { delete(fam, allocator); return {}, e4 }
	if disp > 4 { delete(fam, allocator); return {}, .Invalid_Tag }
	src, e5 := wire_read_opt_str_owned(d, allocator)
	if e5 != .None { delete(fam, allocator); return {}, e5 }
	fb, e6 := wire_read_opt_bytes_owned(d, allocator)
	if e6 != .None {
		delete(fam, allocator)
		if s, ok := src.?; ok { delete(s, allocator) }
		return {}, e6
	}
	res := Font_Face_Payload{
		node_id    = nid,
		family     = fam,
		weight     = wt,
		style      = Font_Style(st),
		display    = Font_Display(disp),
		src_url    = src,
		font_bytes = fb,
	}
	if require_exact && d.pos != len(d.data) {
		font_face_payload_destroy(&res, allocator)
		return {}, .Trailing_Bytes
	}
	return res, .None
}

wire_read_css_env :: proc(d: ^Wire_Decoder, require_exact := true) -> (CSS_Env, Wire_Error) {
	top, e0 := wire_read_f64(d)
	if e0 != .None { return {}, e0 }
	right, e1 := wire_read_f64(d)
	if e1 != .None { return {}, e1 }
	bottom, e2 := wire_read_f64(d)
	if e2 != .None { return {}, e2 }
	left, e3 := wire_read_f64(d)
	if e3 != .None { return {}, e3 }
	kbd, e4 := wire_read_f64(d)
	if e4 != .None { return {}, e4 }
	if require_exact && d.pos != len(d.data) {
		return {}, .Trailing_Bytes
	}
	return CSS_Env{
		safe_area_top    = top,
		safe_area_right  = right,
		safe_area_bottom = bottom,
		safe_area_left   = left,
		keyboard_height  = kbd,
	}, .None
}

wire_read_client_profile :: proc(d: ^Wire_Decoder, allocator := context.allocator) -> (Client_Profile, Wire_Error) {
	dial, e0 := wire_read_str_owned(d, allocator)
	if e0 != .None { return {}, e0 }
	mt, e1 := wire_read_str_owned(d, allocator)
	if e1 != .None { delete(dial, allocator); return {}, e1 }
	params, e2 := wire_read_kv_list_owned(d, allocator)
	if e2 != .None { delete(dial, allocator); delete(mt, allocator); return {}, e2 }
	return Client_Profile{dialect = dial, media_type = mt, params = params}, .None
}

wire_read_element_definition_spec :: proc(d: ^Wire_Decoder, allocator := context.allocator) -> (Element_Definition_Spec, Wire_Error) {
	el: Element_Definition_Spec
	err: Wire_Error
	if el.tag_name, err = wire_read_str_owned(d, allocator); err != .None { return {}, err }
	if el.observed_attributes, err = wire_read_str_list_owned(d, allocator); err != .None {
		element_definition_spec_destroy(&el, allocator); return {}, err
	}
	if el.form_associated, err = wire_read_bool(d); err != .None {
		element_definition_spec_destroy(&el, allocator); return {}, err
	}
	schema_raw: u8
	if schema_raw, err = wire_read_u8(d); err != .None {
		element_definition_spec_destroy(&el, allocator); return {}, err
	}
	if schema_raw > 7 {
		element_definition_spec_destroy(&el, allocator); return {}, .Invalid_Tag
	}
	el.control_state_schema = Control_State_Schema(schema_raw)
	if el.default_aria_role, err = wire_read_str_owned(d, allocator); err != .None {
		element_definition_spec_destroy(&el, allocator); return {}, err
	}
	if el.template_slots, err = wire_read_str_list_owned(d, allocator); err != .None {
		element_definition_spec_destroy(&el, allocator); return {}, err
	}
	if el.context_specific_modifiers, err = wire_read_bool(d); err != .None {
		element_definition_spec_destroy(&el, allocator); return {}, err
	}
	if el.js_properties, err = wire_read_str_list_owned(d, allocator); err != .None {
		element_definition_spec_destroy(&el, allocator); return {}, err
	}
	if el.js_methods, err = wire_read_str_list_owned(d, allocator); err != .None {
		element_definition_spec_destroy(&el, allocator); return {}, err
	}
	if el.dispatched_events, err = wire_read_str_list_owned(d, allocator); err != .None {
		element_definition_spec_destroy(&el, allocator); return {}, err
	}
	return el, .None
}

wire_read_dialect_manifest :: proc(d: ^Wire_Decoder, allocator := context.allocator) -> (Dialect_Manifest, Wire_Error) {
	if err := wire_check_frame_budget(d); err != .None { return {}, err }
	magic, m_err := wire_read_u32(d)
	if m_err != .None { return {}, m_err }
	if magic != WIRE_MAGIC { return {}, .Invalid_Magic }

	m: Dialect_Manifest
	err: Wire_Error
	if m.dialect, err = wire_read_str_owned(d, allocator); err != .None { return {}, err }
	if m.content_type, err = wire_read_str_owned(d, allocator); err != .None {
		dialect_manifest_destroy(&m, allocator); return {}, err
	}
	if m.vss_media_type, err = wire_read_str_owned(d, allocator); err != .None {
		dialect_manifest_destroy(&m, allocator); return {}, err
	}

	elem_count: u32
	if elem_count, err = wire_read_u32(d); err != .None {
		dialect_manifest_destroy(&m, allocator); return {}, err
	}
	if cerr := wire_check_list_prealloc(d, u64(elem_count), MAX_LIST_ITEMS, 31); cerr != .None {
		dialect_manifest_destroy(&m, allocator); return {}, cerr
	}
	if elem_count > 0 {
		m.elements = make([]Element_Definition_Spec, int(elem_count), allocator)
		for i in 0 ..< int(elem_count) {
			el, el_err := wire_read_element_definition_spec(d, allocator)
			if el_err != .None {
				for j in 0 ..< i { element_definition_spec_destroy(&m.elements[j], allocator) }
				delete(m.elements, allocator)
				m.elements = nil
				dialect_manifest_destroy(&m, allocator)
				return {}, el_err
			}
			m.elements[i] = el
		}
	}
	if m.modifiers, err = wire_read_str_list_owned(d, allocator); err != .None {
		dialect_manifest_destroy(&m, allocator); return {}, err
	}
	if m.native_functions, err = wire_read_str_list_owned(d, allocator); err != .None {
		dialect_manifest_destroy(&m, allocator); return {}, err
	}
	if m.capability_ids, err = wire_read_str_list_owned(d, allocator); err != .None {
		dialect_manifest_destroy(&m, allocator); return {}, err
	}
	if d.pos != len(d.data) {
		dialect_manifest_destroy(&m, allocator)
		return {}, .Trailing_Bytes
	}
	return m, .None
}

wire_read_devtools_info :: proc(d: ^Wire_Decoder, allocator := context.allocator) -> (DevTools_Info, Wire_Error) {
	info: DevTools_Info
	err: Wire_Error
	if info.active, err = wire_read_bool(d); err != .None { return {}, err }
	if info.inspector_url, err = wire_read_str_owned(d, allocator); err != .None { return {}, err }
	if info.frontend_url, err = wire_read_str_owned(d, allocator); err != .None {
		devtools_info_destroy(&info, allocator); return {}, err
	}
	if info.mcp_url, err = wire_read_str_owned(d, allocator); err != .None {
		devtools_info_destroy(&info, allocator); return {}, err
	}
	if info.port, err = wire_read_u16(d); err != .None {
		devtools_info_destroy(&info, allocator); return {}, err
	}
	return info, .None
}

wire_read_envelope_result :: proc(d: ^Wire_Decoder, allocator := context.allocator) -> (Envelope_Result, Wire_Error) {
	res: Envelope_Result
	err: Wire_Error
	if res.root, err = wire_read_subtree_node(d, allocator); err != .None { return {}, err }
	if res.title, err = wire_read_opt_str_owned(d, allocator); err != .None {
		envelope_result_destroy(&res, allocator); return {}, err
	}

	link_count: u32
	if link_count, err = wire_read_u32(d); err != .None {
		envelope_result_destroy(&res, allocator); return {}, err
	}
	if cerr := wire_check_list_prealloc(d, u64(link_count), MAX_LIST_ITEMS, 6); cerr != .None {
		envelope_result_destroy(&res, allocator); return {}, cerr
	}
	if link_count > 0 {
		res.stylesheet_links = make([]Stylesheet_Link, int(link_count), allocator)
		for i in 0 ..< int(link_count) {
			href, e0 := wire_read_str_owned(d, allocator)
			if e0 != .None { envelope_result_destroy(&res, allocator); return {}, e0 }
			mt, e1 := wire_read_opt_str_owned(d, allocator)
			if e1 != .None { delete(href, allocator); envelope_result_destroy(&res, allocator); return {}, e1 }
			mq, e2 := wire_read_opt_str_owned(d, allocator)
			if e2 != .None { delete(href, allocator); if s, ok := mt.?; ok { delete(s, allocator) }; envelope_result_destroy(&res, allocator); return {}, e2 }
			res.stylesheet_links[i] = Stylesheet_Link{href = href, media_type = mt, media_query = mq}
		}
	}

	style_count: u32
	if style_count, err = wire_read_u32(d); err != .None {
		envelope_result_destroy(&res, allocator); return {}, err
	}
	if cerr := wire_check_list_prealloc(d, u64(style_count), MAX_LIST_ITEMS, 5); cerr != .None {
		envelope_result_destroy(&res, allocator); return {}, cerr
	}
	if style_count > 0 {
		res.inline_styles = make([]Inline_Style_Block, int(style_count), allocator)
		for i in 0 ..< int(style_count) {
			mt, e0 := wire_read_opt_str_owned(d, allocator)
			if e0 != .None { envelope_result_destroy(&res, allocator); return {}, e0 }
			body, e1 := wire_read_str_owned(d, allocator)
			if e1 != .None { if s, ok := mt.?; ok { delete(s, allocator) }; envelope_result_destroy(&res, allocator); return {}, e1 }
			res.inline_styles[i] = Inline_Style_Block{media_type = mt, body = body}
		}
	}

	ff_count: u32
	if ff_count, err = wire_read_u32(d); err != .None {
		envelope_result_destroy(&res, allocator); return {}, err
	}
	if cerr := wire_check_list_prealloc(d, u64(ff_count), MAX_LIST_ITEMS, 18); cerr != .None {
		envelope_result_destroy(&res, allocator); return {}, cerr
	}
	if ff_count > 0 {
		res.font_faces = make([]Font_Face_Payload, int(ff_count), allocator)
		for i in 0 ..< int(ff_count) {
			ff, e0 := wire_read_font_face_payload(d, false, allocator)
			if e0 != .None { envelope_result_destroy(&res, allocator); return {}, e0 }
			res.font_faces[i] = ff
		}
	}

	tmpl_count: u32
	if tmpl_count, err = wire_read_u32(d); err != .None {
		envelope_result_destroy(&res, allocator); return {}, err
	}
	if cerr := wire_check_list_prealloc(d, u64(tmpl_count), MAX_LIST_ITEMS, 33); cerr != .None {
		envelope_result_destroy(&res, allocator); return {}, cerr
	}
	if tmpl_count > 0 {
		res.lifecycle_templates = make([]Lifecycle_Template, int(tmpl_count), allocator)
		for i in 0 ..< int(tmpl_count) {
			k, e0 := wire_read_u8(d)
			if e0 != .None || k > 3 { envelope_result_destroy(&res, allocator); return {}, .Invalid_Tag if e0 == .None else e0 }
			p, e1 := wire_read_u8(d)
			if e1 != .None || p > 2 { envelope_result_destroy(&res, allocator); return {}, .Invalid_Tag if e1 == .None else e1 }
			n, e2 := wire_read_subtree_node(d, allocator)
			if e2 != .None { envelope_result_destroy(&res, allocator); return {}, e2 }
			res.lifecycle_templates[i] = Lifecycle_Template{
				kind         = Lifecycle_Kind(k),
				presentation = Lifecycle_Presentation(p),
				node         = n,
			}
		}
	}

	return res, .None
}

wire_read_vss_resolve_result :: proc(d: ^Wire_Decoder, allocator := context.allocator) -> (VSS_Resolve_Result, Wire_Error) {
	if err := wire_check_frame_budget(d); err != .None { return {}, err }
	magic, m_err := wire_read_u32(d)
	if m_err != .None { return {}, m_err }
	if magic != WIRE_MAGIC { return {}, .Invalid_Magic }

	res: VSS_Resolve_Result
	res.node_style_indices = make(map[Node_ID][]u32, 16, allocator)
	err: Wire_Error
	if res.style_table, err = wire_read_str_list_owned(d, allocator); err != .None {
		vss_resolve_result_destroy(&res, allocator); return {}, err
	}

	map_count: u32
	if map_count, err = wire_read_u32(d); err != .None {
		vss_resolve_result_destroy(&res, allocator); return {}, err
	}
	if cerr := wire_check_list_prealloc(d, u64(map_count), MAX_LIST_ITEMS, 12); cerr != .None {
		vss_resolve_result_destroy(&res, allocator); return {}, cerr
	}
	for _ in 0 ..< int(map_count) {
		nid, e0 := wire_read_u64(d)
		if e0 != .None { vss_resolve_result_destroy(&res, allocator); return {}, e0 }
		cnt, e1 := wire_read_u32(d)
		if e1 != .None { vss_resolve_result_destroy(&res, allocator); return {}, e1 }
		if cerr := wire_check_list_prealloc(d, u64(cnt), MAX_LIST_ITEMS, 4); cerr != .None {
			vss_resolve_result_destroy(&res, allocator); return {}, cerr
		}
		idxs := make([]u32, int(cnt), allocator)
		for i in 0 ..< int(cnt) {
			v, e2 := wire_read_u32(d)
			if e2 != .None { delete(idxs, allocator); vss_resolve_result_destroy(&res, allocator); return {}, e2 }
			idxs[i] = v
		}
		res.node_style_indices[nid] = idxs
	}

	ff_count: u32
	if ff_count, err = wire_read_u32(d); err != .None {
		vss_resolve_result_destroy(&res, allocator); return {}, err
	}
	if cerr := wire_check_list_prealloc(d, u64(ff_count), MAX_LIST_ITEMS, 18); cerr != .None {
		vss_resolve_result_destroy(&res, allocator); return {}, cerr
	}
	if ff_count > 0 {
		res.font_faces = make([]Font_Face_Payload, int(ff_count), allocator)
		for i in 0 ..< int(ff_count) {
			ff, e0 := wire_read_font_face_payload(d, false, allocator)
			if e0 != .None { vss_resolve_result_destroy(&res, allocator); return {}, e0 }
			res.font_faces[i] = ff
		}
	}

	diag_count: u32
	if diag_count, err = wire_read_u32(d); err != .None {
		vss_resolve_result_destroy(&res, allocator); return {}, err
	}
	if cerr := wire_check_list_prealloc(d, u64(diag_count), MAX_LIST_ITEMS, 5); cerr != .None {
		vss_resolve_result_destroy(&res, allocator); return {}, cerr
	}
	if diag_count > 0 {
		res.diagnostics = make([]VSS_Diagnostic, int(diag_count), allocator)
		for i in 0 ..< int(diag_count) {
			sev, e0 := wire_read_u8(d)
			if e0 != .None { vss_resolve_result_destroy(&res, allocator); return {}, e0 }
			msg, e1 := wire_read_str_owned(d, allocator)
			if e1 != .None { vss_resolve_result_destroy(&res, allocator); return {}, e1 }
			res.diagnostics[i] = VSS_Diagnostic{severity = sev, message = msg}
		}
	}
	return res, .None
}

wire_read_host_summary :: proc(d: ^Wire_Decoder) -> (Host_Summary, Wire_Error) {
	magic, m_err := wire_read_u32(d)
	if m_err != .None { return {}, m_err }
	if magic != WIRE_MAGIC { return {}, .Invalid_Magic }

	s: Host_Summary
	err: Wire_Error
	if s.is_started, err = wire_read_bool(d); err != .None { return {}, err }
	if s.is_shutdown, err = wire_read_bool(d); err != .None { return {}, err }
	if s.is_offline, err = wire_read_bool(d); err != .None { return {}, err }
	if s.open_tabs, err = wire_read_u32(d); err != .None { return {}, err }
	if s.recorded_inputs, err = wire_read_u32(d); err != .None { return {}, err }
	if s.recorded_navs, err = wire_read_u32(d); err != .None { return {}, err }
	if s.recorded_dialogs, err = wire_read_u32(d); err != .None { return {}, err }
	if s.recorded_profiles, err = wire_read_u32(d); err != .None { return {}, err }
	if s.recorded_reach, err = wire_read_u32(d); err != .None { return {}, err }
	if s.recorded_prefs, err = wire_read_u32(d); err != .None { return {}, err }
	if s.recorded_memory, err = wire_read_u32(d); err != .None { return {}, err }
	if s.capability_count, err = wire_read_u32(d); err != .None { return {}, err }
	if s.layout_update_count, err = wire_read_u64(d); err != .None { return {}, err }
	if s.flush_storage_count, err = wire_read_u64(d); err != .None { return {}, err }
	if s.resync_request_count, err = wire_read_u64(d); err != .None { return {}, err }
	return s, .None
}
