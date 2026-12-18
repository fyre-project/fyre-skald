package fyre_bridge

import "core:strings"
import "core:testing"

@(test)
test_crane_mock_version_and_vml_roundtrip :: proc(t: ^testing.T) {
	ver := crane_version_string()
	testing.expect_value(t, ver, "0.3.0")

	next_id: Node_ID = 1
	vml := `<VStack spacing="8"><Text>Hello Skald</Text></VStack>`
	root, err_msg, ok := vml_parse_raw(vml, &next_id)
	defer subtree_node_destroy(&root)
	defer delete(err_msg)
	testing.expect(t, ok)
	testing.expect(t, next_id > 1)

	ser, sok := vml_serialize(&root)
	defer delete(ser)
	testing.expect(t, sok)
	testing.expect_value(t, ser, vml)
}

@(test)
test_wire_magic_and_input_event_tag_7_rejected :: proc(t: ^testing.T) {
	// Verify magic bytes are 01 52 59 46 little-endian
	enc := wire_encoder_init()
	defer wire_encoder_destroy(&enc)
	commit := Render_Commit{tab_id = 1, sequence = 1}
	err := wire_write_render_commit(&enc, &commit)
	testing.expect_value(t, err, Wire_Error.None)
	testing.expect(t, len(enc.buf) >= 4)
	testing.expect_value(t, enc.buf[0], u8(0x01))
	testing.expect_value(t, enc.buf[1], u8(0x52))
	testing.expect_value(t, enc.buf[2], u8(0x59))
	testing.expect_value(t, enc.buf[3], u8(0x46))

	// Verify InputEvent tag 7 is rejected as Invalid_Tag
	bad_input := []u8{7, 1, 0, 0, 0, 0, 0, 0, 0}
	dec := wire_decoder_init(bad_input)
	ev, ierr := wire_read_input_event(&dec)
	defer input_event_destroy(&ev)
	testing.expect_value(t, ierr, Wire_Error.Invalid_Tag)
}

@(test)
test_wire_deep_2000_iterative_and_dag_rejection :: proc(t: ^testing.T) {
	// Build a 2,000-deep tree iteratively without recursion
	cur := Subtree_Node{
		id         = 2001,
		kind       = .Text,
		text_value = strings.clone("leaf-2000"),
	}
	for depth := 2000; depth >= 1; depth -= 1 {
		children := make([]Subtree_Node, 1)
		children[0] = cur
		cur = Subtree_Node{
			id       = Node_ID(depth),
			kind     = .Element,
			tag_name = strings.clone("Col"),
			children = children,
		}
	}
	defer subtree_node_destroy(&cur)

	enc := wire_encoder_init()
	defer wire_encoder_destroy(&enc)
	werr := wire_write_subtree_node(&enc, &cur)
	testing.expect_value(t, werr, Wire_Error.None)

	dec := wire_decoder_init(enc.buf[:])
	decoded, derr := wire_read_subtree_node(&dec)
	defer subtree_node_destroy(&decoded)
	testing.expect_value(t, derr, Wire_Error.None)

	steps := 0
	p := &decoded
	for len(p.children) > 0 {
		p = &p.children[0]
		steps += 1
	}
	testing.expect_value(t, steps, 2000)
	testing.expect_value(t, p.id, Node_ID(2001))
	testing.expect_value(t, p.text_value, "leaf-2000")

	// Duplicate ID inside subtree MUST be rejected during encode
	dup_child := make([]Subtree_Node, 1)
	dup_child[0] = Subtree_Node{id = 42, kind = .Text, text_value = strings.clone("dup")}
	dup_root := Subtree_Node{id = 42, kind = .Element, tag_name = strings.clone("Col"), children = dup_child}
	defer subtree_node_destroy(&dup_root)
	enc2 := wire_encoder_init()
	defer wire_encoder_destroy(&enc2)
	testing.expect_value(t, wire_write_subtree_node(&enc2, &dup_root), Wire_Error.Duplicate_Node_ID)
}

@(test)
test_node_store_sequences_rollback_and_draft_reconciliation :: proc(t: ^testing.T) {
	store: Fyre_Node_Store
	node_store_init(&store)
	defer node_store_destroy(&store)

	// 1. Sequence 0 rejected
	c0 := Render_Commit{tab_id = 1, sequence = 0}
	o0 := node_store_apply_commit(&store, &c0)
	defer commit_outcome_destroy(&o0)
	testing.expect_value(t, o0.status, Commit_Status.Rejected)
	testing.expect_value(t, o0.reject_reason, Commit_Reject_Reason.Zero_Sequence)

	// 2. Apply sequence 1 ResetDocument
	attrs := make([]Key_Value, 1)
	attrs[0] = Key_Value{key = strings.clone("value"), value = strings.clone("initial")}
	ops1 := make([]Render_Op, 1)
	ops1[0] = Render_Op_Reset_Document{
		root = Subtree_Node{id = 1, kind = .Element, tag_name = strings.clone("TextInput"), attributes = attrs},
	}
	c1 := Render_Commit{tab_id = 1, sequence = 1, ops = ops1}
	defer render_commit_destroy(&c1)
	o1 := node_store_apply_commit(&store, &c1)
	defer commit_outcome_destroy(&o1)
	testing.expect_value(t, o1.status, Commit_Status.Applied)
	testing.expect_value(t, store.last_applied_sequence, u64(1))

	// 3. Duplicate sequence 1 ignored
	o1_dup := node_store_apply_commit(&store, &c1)
	defer commit_outcome_destroy(&o1_dup)
	testing.expect_value(t, o1_dup.status, Commit_Status.Ignored_Duplicate)

	// 4. u64::MAX -> 1 wraparound
	store.last_applied_sequence = max(u64)
	testing.expect_value(t, classify_commit_sequence(max(u64), 0), Sequence_Check.Zero_Invalid)
	testing.expect_value(t, classify_commit_sequence(max(u64), 1), Sequence_Check.Valid)
	store.last_applied_sequence = 1

	// 5. Unidirectional local text edit + reconciliation
	rev1, _, _ := node_store_record_local_text_edit(&store, 1, "H", 1, 1)
	rev2, _, _ := node_store_record_local_text_edit(&store, 1, "Hi", 2, 2)
	testing.expect_value(t, rev1, u64(1))
	testing.expect_value(t, rev2, u64(2))
	// DOM attribute MUST stay untouched ("initial")!
	n1, _ := node_store_get(&store, 1)
	val_attr, _ := fyre_node_attr(n1, "value")
	testing.expect_value(t, val_attr, "initial")

	// Stale echo (ack=1 < 2) MUST be ignored
	ops_stale := make([]Render_Op, 1)
	ops_stale[0] = Render_Op_Set_Control_State{
		node_id = 1,
		state = Control_State_Text{value = strings.clone("H"), selection_start = i32(1), selection_end = i32(1)},
		acknowledged_edit_revision = 1,
	}
	c2 := Render_Commit{tab_id = 1, sequence = 2, ops = ops_stale}
	defer render_commit_destroy(&c2)
	o2 := node_store_apply_commit(&store, &c2)
	defer commit_outcome_destroy(&o2)
	disp, s0, s1 := node_store_displayed_text(&store, 1)
	testing.expect_value(t, disp, "Hi")
	testing.expect_value(t, s0, i32(2))
	testing.expect_value(t, s1, i32(2))

	// Authoritative server override (ack=0) MUST win immediately
	ops_override := make([]Render_Op, 1)
	ops_override[0] = Render_Op_Set_Control_State{
		node_id = 1,
		state = Control_State_Text{value = strings.clone("SERVER"), selection_start = i32(6), selection_end = i32(6)},
		acknowledged_edit_revision = 0,
	}
	c3 := Render_Commit{tab_id = 1, sequence = 3, ops = ops_override}
	defer render_commit_destroy(&c3)
	o3 := node_store_apply_commit(&store, &c3)
	defer commit_outcome_destroy(&o3)
	disp2, s2, _ := node_store_displayed_text(&store, 1)
	testing.expect_value(t, disp2, "SERVER")
	testing.expect_value(t, s2, i32(6))
}

@(test)
test_security_url_and_image_bomb_cap :: proc(t: ^testing.T) {
	_, err1 := sanitize_url("javascript:alert(1)", .Link)
	testing.expect(t, err1 != .None)
	_, err2 := sanitize_url("file:///etc/passwd", .Share)
	testing.expect(t, err2 != .None)
	_, err3 := sanitize_url("https://example.com/path?a=1", .Share)
	testing.expect_value(t, err3, Url_Error.None)

	// Fake PNG IHDR claiming 8192 x 8192 (image bomb > 4096x4096) MUST fail pre-decode!
	png_bomb := []u8{
		0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A,
		0x00, 0x00, 0x00, 0x0D, 'I', 'H', 'D', 'R',
		0x00, 0x00, 0x20, 0x00, // width = 8192
		0x00, 0x00, 0x20, 0x00, // height = 8192
	}
	w, h, ok := validate_image_header_bounds(png_bomb)
	testing.expect_value(t, w, 8192)
	testing.expect_value(t, h, 8192)
	testing.expect(t, !ok)
}

when ODIN_DEBUG {
	@(test)
	test_devtools_guard_security :: proc(t: ^testing.T) {
		_, non_loopback_ok := devtools_guard_create("0.0.0.0")
		testing.expect(t, !non_loopback_ok)

		g, ok := devtools_guard_create("127.0.0.1")
		defer devtools_guard_destroy(&g)
		testing.expect(t, ok)
		testing.expect_value(t, len(g.bearer_token), 64)

		// Missing token -> 401
		testing.expect_value(t, devtools_guard_authorize_request(&g, "", ""), 401)
		// Cross-origin Origin -> 403
		auth := strings.concatenate({"Bearer ", g.bearer_token})
		defer delete(auth)
		testing.expect_value(t, devtools_guard_authorize_request(&g, "https://evil.example", auth), 403)
		// Valid loopback + exact 256-bit Bearer -> 200
		testing.expect_value(t, devtools_guard_authorize_request(&g, "http://127.0.0.1:9222", auth), 200)
	}
}
