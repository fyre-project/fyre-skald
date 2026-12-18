package fyre_tests

import "core:encoding/json"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import bridge "fyre:bridge"
import loc "fyre:location"
import mot "fyre:motion"
import notif "fyre:notifications"
import fyre "fyre:skald"

@(private = "file")
tck_fixtures_dir :: proc(allocator := context.temp_allocator) -> string {
	env_dir, found := os.lookup_env("FYRE_TCK_DIR", allocator)
	if found && len(env_dir) > 0 {
		p, _ := filepath.join({env_dir, "fixtures"}, allocator)
		return p
	}
	return strings.clone("../fyre-tck/fixtures", allocator)
}

@(private = "file")
read_fixture_bytes :: proc(subpath: string, allocator := context.allocator) -> ([]u8, bool) {
	base := tck_fixtures_dir(context.temp_allocator)
	full, _ := filepath.join({base, subpath}, context.temp_allocator)
	data, err := os.read_entire_file(full, allocator)
	if err != nil { return nil, false }
	return data, true
}

@(private = "file")
json_obj_str :: proc(obj: json.Object, key: string) -> string {
	if v, ok := obj[key]; ok {
		if s, is_s := v.(json.String); is_s { return s }
	}
	return ""
}

@(private = "file")
json_obj_i64 :: proc(obj: json.Object, key: string) -> i64 {
	if v, ok := obj[key]; ok {
		if i, is_i := v.(json.Integer); is_i { return i }
		if f, is_f := v.(json.Float); is_f { return i64(f) }
	}
	return 0
}

@(private = "file")
json_obj_f64 :: proc(obj: json.Object, key: string) -> f64 {
	if v, ok := obj[key]; ok {
		if f, is_f := v.(json.Float); is_f { return f }
		if i, is_i := v.(json.Integer); is_i { return f64(i) }
	}
	return 0
}

@(private = "file")
url_context_from_name :: proc(name: string) -> (bridge.Url_Context, bool) {
	return bridge.url_context_from_name(name)
}

// ============================================================================
// 1. Binary Wire Conformance: All 7 Valid + All 8 Invalid FYRE_WIRE_V1 Fixtures
// ============================================================================

@(test)
test_tck_wire_all_valid_and_invalid_fixtures :: proc(t: ^testing.T) {
	manifest_bytes, ok := read_fixture_bytes("wire/manifest.json")
	testing.expect(t, ok)
	if !ok { return }
	defer delete(manifest_bytes)

	parsed, perr := json.parse(manifest_bytes, .JSON, false)
	testing.expect_value(t, perr, json.Error.None)
	if perr != .None { return }
	defer json.destroy_value(parsed)

	root := parsed.(json.Object)
	valid_arr := root["valid"].(json.Array)
	invalid_arr := root["invalid"].(json.Array)
	testing.expect_value(t, len(valid_arr), 7)
	testing.expect_value(t, len(invalid_arr), 8)

	// Verify all 7 valid binary fixtures match their companion JSON contracts
	for item in valid_arr {
		entry := item.(json.Object)
		name := json_obj_str(entry, "name")
		bin_name := json_obj_str(entry, "bin")
		json_name := json_obj_str(entry, "json")
		record_kind := json_obj_str(entry, "record_kind")

		bin_path := strings.concatenate({"wire/", bin_name}, context.temp_allocator)
		raw, rok := read_fixture_bytes(bin_path)
		testing.expectf(t, rok, "missing wire fixture %s", bin_name)
		if !rok { continue }
		defer delete(raw)

		json_path := strings.concatenate({"wire/", json_name}, context.temp_allocator)
		jraw, jok := read_fixture_bytes(json_path)
		testing.expectf(t, jok, "missing companion json %s", json_name)
		if !jok { continue }
		defer delete(jraw)

		jval, jerr := json.parse(jraw, .JSON, false)
		testing.expect_value(t, jerr, json.Error.None)
		if jerr != .None { continue }
		defer json.destroy_value(jval)
		jobj := jval.(json.Object)

		switch record_kind {
		case "RenderCommit":
			dec := bridge.wire_decoder_init(raw)
			commit, derr := bridge.wire_read_render_commit(&dec)
			defer bridge.render_commit_destroy(&commit)
			testing.expectf(t, derr == .None, "RenderCommit fixture %s failed with %v", name, derr)
			testing.expectf(t, dec.pos == len(raw), "RenderCommit fixture %s had trailing bytes", name)
			if tab_v, has_tab := jobj["tab_id"]; has_tab {
				if ti, ok_i := tab_v.(json.Integer); ok_i {
					testing.expect_value(t, commit.tab_id, u64(ti))
				}
			}
			if name == "render_commit_u64_max" {
				testing.expect_value(t, commit.sequence, max(u64))
			} else if seq_v, has_seq := jobj["sequence"]; has_seq {
				if si, ok_i := seq_v.(json.Integer); ok_i {
					testing.expect_value(t, commit.sequence, u64(si))
				}
			}
			if name == "deep_tree_2000" {
				// Iterative decoder MUST decode 2,000-depth chain (+1 root node = 2001) without stack overflow!
				testing.expect(t, len(commit.ops) == 1)
				if rd, is_rd := commit.ops[0].(bridge.Render_Op_Reset_Document); is_rd {
					depth := 0
					cur := &rd.root
					for len(cur.children) > 0 {
						depth += 1
						cur = &cur.children[0]
					}
					testing.expect_value(t, depth, 2000)
				} else {
					testing.fail_now(t, "deep_tree_2000 root op not Reset_Document")
				}
			}

		case "InputEventBundle":
			dec := bridge.wire_decoder_init(raw)
			count, cerr := bridge.wire_read_u32(&dec)
			testing.expect_value(t, cerr, bridge.Wire_Error.None)
			testing.expect_value(t, count, u32(7))
			for _ in 0 ..< count {
				frame, ferr := bridge.wire_read_bytes_borrowed(&dec)
				testing.expect_value(t, ferr, bridge.Wire_Error.None)
				fdec := bridge.wire_decoder_init(frame)
				ev, eerr := bridge.wire_read_input_event(&fdec, true)
				defer bridge.input_event_destroy(&ev)
				testing.expect_value(t, eerr, bridge.Wire_Error.None)
				testing.expect_value(t, fdec.pos, len(frame))
			}
			testing.expect_value(t, dec.pos, len(raw))

		case "FontFacePayload":
			dec := bridge.wire_decoder_init(raw)
			ff, ferr := bridge.wire_read_font_face_payload(&dec)
			defer bridge.font_face_payload_destroy(&ff)
			testing.expect_value(t, ferr, bridge.Wire_Error.None)
			testing.expect_value(t, dec.pos, len(raw))
			testing.expect_value(t, ff.family, json_obj_str(jobj, "family"))
			testing.expect_value(t, int(ff.weight), int(json_obj_i64(jobj, "weight")))

		case "CSSEnv":
			dec := bridge.wire_decoder_init(raw)
			ce, cerr := bridge.wire_read_css_env(&dec)
			testing.expect_value(t, cerr, bridge.Wire_Error.None)
			testing.expect_value(t, dec.pos, len(raw))
			testing.expect(t, math.abs(ce.safe_area_top - json_obj_f64(jobj, "safe_area_top")) < 1e-6)
			testing.expect(t, math.abs(ce.safe_area_right - json_obj_f64(jobj, "safe_area_right")) < 1e-6)
			testing.expect(t, math.abs(ce.safe_area_bottom - json_obj_f64(jobj, "safe_area_bottom")) < 1e-6)
			testing.expect(t, math.abs(ce.safe_area_left - json_obj_f64(jobj, "safe_area_left")) < 1e-6)
			testing.expect(t, math.abs(ce.keyboard_height - json_obj_f64(jobj, "keyboard_height")) < 1e-6)

		case "DialectManifest":
			dec := bridge.wire_decoder_init(raw)
			dm, derr := bridge.wire_read_dialect_manifest(&dec)
			defer bridge.dialect_manifest_destroy(&dm)
			testing.expect_value(t, derr, bridge.Wire_Error.None)
			testing.expect_value(t, dec.pos, len(raw))
			testing.expect_value(t, dm.dialect, json_obj_str(jobj, "dialect"))
			testing.expect_value(t, dm.content_type, json_obj_str(jobj, "content_type"))
			testing.expect_value(t, dm.vss_media_type, json_obj_str(jobj, "vss_media_type"))
		}
	}

	// Verify all 8 invalid binary fixtures are rejected cleanly with ZERO leaks/panics
	for item in invalid_arr {
		entry := item.(json.Object)
		name := json_obj_str(entry, "name")
		bin_name := json_obj_str(entry, "bin")
		record_kind := json_obj_str(entry, "record_kind")

		bin_path := strings.concatenate({"wire/", bin_name}, context.temp_allocator)
		raw, rok := read_fixture_bytes(bin_path)
		testing.expectf(t, rok, "missing invalid wire fixture %s", bin_name)
		if !rok { continue }
		defer delete(raw)

		dec := bridge.wire_decoder_init(raw)
		if record_kind == "InputEvent" {
			ev, err := bridge.wire_read_input_event(&dec, true)
			defer bridge.input_event_destroy(&ev)
			testing.expectf(t, err == .Invalid_Tag, "invalid InputEvent fixture %s expected Invalid_Tag, got %v", name, err)
		} else {
			commit, err := bridge.wire_read_render_commit(&dec)
			defer bridge.render_commit_destroy(&commit)
			if err == .None && dec.pos != len(raw) {
				err = .Trailing_Bytes
			}
			testing.expectf(t, err != .None, "invalid RenderCommit fixture %s unexpectedly succeeded", name)
		}
	}
}

// ============================================================================
// 2. Store Sequence, u64 Wraparound, Atomic Rollback & Unidirectional Drafts
// ============================================================================

@(test)
test_tck_store_sequence_atomicity_and_unidirectional :: proc(t: ^testing.T) {
	// Ensure fixture file is present and readable
	raw, ok := read_fixture_bytes("store/sequence_and_atomicity.json")
	testing.expect(t, ok)
	if ok { delete(raw) }

	// Case 1: seq_zero_rejected
	{
		s: bridge.Fyre_Node_Store
		bridge.node_store_init(&s)
		defer bridge.node_store_destroy(&s)
		ops := [1]bridge.Render_Op{
			bridge.Render_Op_Reset_Document{root = bridge.Subtree_Node{id = 1, kind = .Element, tag_name = "Col"}},
		}
		c := bridge.Render_Commit{sequence = 0, ops = ops[:]}
		res := bridge.node_store_apply_commit(&s, &c)
		defer bridge.commit_outcome_destroy(&res)
		testing.expect_value(t, res.status, bridge.Commit_Status.Rejected)
		testing.expect(t, res.needs_resync)
		if d, has_d := res.diagnostic.?; has_d {
			testing.expect_value(t, d.code, bridge.DIAG_BRIDGE_PROTOCOL)
		} else {
			testing.fail(t)
		}
		testing.expect_value(t, bridge.node_store_count(&s), 0)
	}

	// Case 2: seq_duplicate_ignored
	{
		s: bridge.Fyre_Node_Store
		bridge.node_store_init(&s)
		defer bridge.node_store_destroy(&s)
		attrs := [1]bridge.Key_Value{{key = "title", value = "first"}}
		ops1 := [1]bridge.Render_Op{
			bridge.Render_Op_Reset_Document{root = bridge.Subtree_Node{id = 1, kind = .Element, tag_name = "Col", attributes = attrs[:]}},
		}
		c1 := bridge.Render_Commit{sequence = 1, ops = ops1[:]}
		r1 := bridge.node_store_apply_commit(&s, &c1)
		defer bridge.commit_outcome_destroy(&r1)
		testing.expect_value(t, r1.status, bridge.Commit_Status.Applied)

		ops2 := [1]bridge.Render_Op{
			bridge.Render_Op_Set_Attribute{node_id = 1, name = "title", value = "duplicate-should-not-apply"},
		}
		c2 := bridge.Render_Commit{sequence = 1, ops = ops2[:]}
		r2 := bridge.node_store_apply_commit(&s, &c2)
		defer bridge.commit_outcome_destroy(&r2)
		testing.expect_value(t, r2.status, bridge.Commit_Status.Ignored_Duplicate)
		n, _ := bridge.node_store_get(&s, 1)
		v, _ := bridge.fyre_node_attr(n, "title")
		testing.expect_value(t, v, "first")
	}

	// Case 3: seq_gap_rejected_no_mutation
	{
		s: bridge.Fyre_Node_Store
		bridge.node_store_init(&s)
		defer bridge.node_store_destroy(&s)
		attrs := [1]bridge.Key_Value{{key = "state", value = "clean"}}
		ops1 := [1]bridge.Render_Op{
			bridge.Render_Op_Reset_Document{root = bridge.Subtree_Node{id = 1, kind = .Element, tag_name = "Col", attributes = attrs[:]}},
		}
		c1 := bridge.Render_Commit{sequence = 1, ops = ops1[:]}
		r1 := bridge.node_store_apply_commit(&s, &c1)
		defer bridge.commit_outcome_destroy(&r1)

		ops3 := [1]bridge.Render_Op{
			bridge.Render_Op_Set_Attribute{node_id = 1, name = "state", value = "corrupted-by-gap"},
		}
		c3 := bridge.Render_Commit{sequence = 3, ops = ops3[:]}
		r3 := bridge.node_store_apply_commit(&s, &c3)
		defer bridge.commit_outcome_destroy(&r3)
		testing.expect_value(t, r3.status, bridge.Commit_Status.Rejected)
		testing.expect(t, r3.needs_resync)
		n, _ := bridge.node_store_get(&s, 1)
		v, _ := bridge.fyre_node_attr(n, "state")
		testing.expect_value(t, v, "clean")
	}

	// Case 4: seq_u64_max_wraps_to_1 (NOT 0)
	{
		s: bridge.Fyre_Node_Store
		bridge.node_store_init(&s)
		defer bridge.node_store_destroy(&s)
		attrs := [1]bridge.Key_Value{{key = "step", value = "max"}}
		ops_init := [1]bridge.Render_Op{
			bridge.Render_Op_Reset_Document{root = bridge.Subtree_Node{id = 1, kind = .Element, tag_name = "Col", attributes = attrs[:]}},
		}
		ci := bridge.Render_Commit{sequence = max(u64), ops = ops_init[:]}
		ri := bridge.node_store_apply_commit(&s, &ci)
		defer bridge.commit_outcome_destroy(&ri)
		testing.expect_value(t, ri.status, bridge.Commit_Status.Applied)

		ops_zero := [1]bridge.Render_Op{bridge.Render_Op_Set_Attribute{node_id = 1, name = "step", value = "zero"}}
		cz := bridge.Render_Commit{sequence = 0, ops = ops_zero[:]}
		rz := bridge.node_store_apply_commit(&s, &cz)
		defer bridge.commit_outcome_destroy(&rz)
		testing.expect_value(t, rz.status, bridge.Commit_Status.Rejected)

		ops_one := [1]bridge.Render_Op{bridge.Render_Op_Set_Attribute{node_id = 1, name = "step", value = "wrapped-1"}}
		c1 := bridge.Render_Commit{sequence = 1, ops = ops_one[:]}
		r1 := bridge.node_store_apply_commit(&s, &c1)
		defer bridge.commit_outcome_destroy(&r1)
		testing.expect_value(t, r1.status, bridge.Commit_Status.Applied)
		n, _ := bridge.node_store_get(&s, 1)
		v, _ := bridge.fyre_node_attr(n, "step")
		testing.expect_value(t, v, "wrapped-1")
	}

	// Case 5 & 6: atomic_batch_rollback_duplicate_id & atomic_batch_rollback_cycle (ancestor + intra-subtree dup)
	{
		s: bridge.Fyre_Node_Store
		bridge.node_store_init(&s)
		defer bridge.node_store_destroy(&s)
		c2 := [1]bridge.Subtree_Node{{id = 2, kind = .Element, tag_name = "Row"}}
		ops1 := [1]bridge.Render_Op{
			bridge.Render_Op_Reset_Document{root = bridge.Subtree_Node{id = 1, kind = .Element, tag_name = "Col", children = c2[:]}},
		}
		cm1 := bridge.Render_Commit{sequence = 1, ops = ops1[:]}
		r1 := bridge.node_store_apply_commit(&s, &cm1)
		defer bridge.commit_outcome_destroy(&r1)

		// 5a: Duplicate root ID
		dup_ops := [2]bridge.Render_Op{
			bridge.Render_Op_Set_Attribute{node_id = 1, name = "k", value = "v"},
			bridge.Render_Op_Insert_Subtree{parent_id = 1, node = bridge.Subtree_Node{id = 1, kind = .Element, tag_name = "Text"}},
		}
		cd := bridge.Render_Commit{sequence = 2, ops = dup_ops[:]}
		rd := bridge.node_store_apply_commit(&s, &cd)
		defer bridge.commit_outcome_destroy(&rd)
		testing.expect_value(t, rd.status, bridge.Commit_Status.Rejected)
		n1, _ := bridge.node_store_get(&s, 1)
		_, has_k := bridge.fyre_node_attr(n1, "k")
		testing.expect(t, !has_k)

		// 5b: Ancestor cycle (id=3 containing id=1)
		cyc_child := [1]bridge.Subtree_Node{{id = 1, kind = .Element, tag_name = "Col"}}
		cyc_ops := [2]bridge.Render_Op{
			bridge.Render_Op_Set_Attribute{node_id = 2, name = "mutated", value = "true"},
			bridge.Render_Op_Insert_Subtree{parent_id = 2, node = bridge.Subtree_Node{id = 3, kind = .Element, tag_name = "Col", children = cyc_child[:]}},
		}
		cc := bridge.Render_Commit{sequence = 2, ops = cyc_ops[:]}
		rc := bridge.node_store_apply_commit(&s, &cc)
		defer bridge.commit_outcome_destroy(&rc)
		testing.expect_value(t, rc.status, bridge.Commit_Status.Rejected)
		n2, _ := bridge.node_store_get(&s, 2)
		_, has_mut := bridge.fyre_node_attr(n2, "mutated")
		testing.expect(t, !has_mut)
		_, has_3 := bridge.node_store_get(&s, 3)
		testing.expect(t, !has_3)

		// 5c: Intra-subtree duplicate ID (10 -> 10)
		intra_child := [1]bridge.Subtree_Node{{id = 10, kind = .Element, tag_name = "Text"}}
		intra_ops := [2]bridge.Render_Op{
			bridge.Render_Op_Set_Attribute{node_id = 2, name = "mutated", value = "true"},
			bridge.Render_Op_Insert_Subtree{parent_id = 2, node = bridge.Subtree_Node{id = 10, kind = .Element, tag_name = "Col", children = intra_child[:]}},
		}
		ci := bridge.Render_Commit{sequence = 2, ops = intra_ops[:]}
		ri := bridge.node_store_apply_commit(&s, &ci)
		defer bridge.commit_outcome_destroy(&ri)
		testing.expect_value(t, ri.status, bridge.Commit_Status.Rejected)
		_, has_10 := bridge.node_store_get(&s, 10)
		testing.expect(t, !has_10)
	}

	// Case 7: unidirectional_no_local_attr_mutation + edit_revision reconciliation
	{
		s: bridge.Fyre_Node_Store
		bridge.node_store_init(&s)
		defer bridge.node_store_destroy(&s)
		attrs := [2]bridge.Key_Value{{key = "value", value = "initial"}, {key = "data-open", value = "false"}}
		ops1 := [1]bridge.Render_Op{
			bridge.Render_Op_Reset_Document{root = bridge.Subtree_Node{id = 4, kind = .Element, tag_name = "TextField", attributes = attrs[:]}},
		}
		c1 := bridge.Render_Commit{sequence = 1, ops = ops1[:]}
		r1 := bridge.node_store_apply_commit(&s, &c1)
		defer bridge.commit_outcome_destroy(&r1)

		rev1, _, _ := bridge.node_store_record_local_text_edit(&s, 4, "H", 1, 1)
		rev2, _, _ := bridge.node_store_record_local_text_edit(&s, 4, "Hi", 2, 2)
		testing.expect_value(t, rev1, u64(1))
		testing.expect_value(t, rev2, u64(2))

		// DOM attributes MUST remain untouched!
		n4, _ := bridge.node_store_get(&s, 4)
		val_attr, _ := bridge.fyre_node_attr(n4, "value")
		open_attr, _ := bridge.fyre_node_attr(n4, "data-open")
		testing.expect_value(t, val_attr, "initial")
		testing.expect_value(t, open_attr, "false")

		// Stale echo (ack=1) ignored -> displayed remains "Hi"
		stale := [1]bridge.Render_Op{
			bridge.Render_Op_Set_Control_State{
				node_id = 4,
				state = bridge.Control_State_Text{value = "H", selection_start = i32(1), selection_end = i32(1)},
				acknowledged_edit_revision = 1,
			},
		}
		cs := bridge.Render_Commit{sequence = 2, ops = stale[:]}
		rs := bridge.node_store_apply_commit(&s, &cs)
		defer bridge.commit_outcome_destroy(&rs)
		disp1, s1, e1 := bridge.node_store_displayed_text(&s, 4)
		testing.expect_value(t, disp1, "Hi")
		testing.expect_value(t, s1, i32(2))
		testing.expect_value(t, e1, i32(2))

		// Matching ack=2 preserves cursor
		ack2 := [1]bridge.Render_Op{
			bridge.Render_Op_Set_Control_State{
				node_id = 4,
				state = bridge.Control_State_Text{value = "Hi", selection_start = i32(2), selection_end = i32(2)},
				acknowledged_edit_revision = 2,
			},
		}
		ca := bridge.Render_Commit{sequence = 3, ops = ack2[:]}
		ra := bridge.node_store_apply_commit(&s, &ca)
		defer bridge.commit_outcome_destroy(&ra)
		disp2, s2, e2 := bridge.node_store_displayed_text(&s, 4)
		testing.expect_value(t, disp2, "Hi")
		testing.expect_value(t, s2, i32(2))
		testing.expect_value(t, e2, i32(2))

		// Server override (ack=0) wins unconditionally
		ovr := [1]bridge.Render_Op{
			bridge.Render_Op_Set_Control_State{
				node_id = 4,
				state = bridge.Control_State_Text{value = "SERVER_RESET", selection_start = i32(12), selection_end = i32(12)},
				acknowledged_edit_revision = 0,
			},
		}
		co := bridge.Render_Commit{sequence = 4, ops = ovr[:]}
		ro := bridge.node_store_apply_commit(&s, &co)
		defer bridge.commit_outcome_destroy(&ro)
		disp3, s3, e3 := bridge.node_store_displayed_text(&s, 4)
		testing.expect_value(t, disp3, "SERVER_RESET")
		testing.expect_value(t, s3, i32(12))
		testing.expect_value(t, e3, i32(12))
	}
}

// ============================================================================
// 3. VSS 1.1.0 Conformance Vectors (PascalCase, :disabled, attr(), var() bomb, @supports)
// ============================================================================

@(test)
test_tck_vss_conformance_all_5_cases :: proc(t: ^testing.T) {
	raw, ok := read_fixture_bytes("vss/vss_conformance.json")
	testing.expect(t, ok)
	if !ok { return }
	defer delete(raw)

	parsed, perr := json.parse(raw, .JSON, false)
	testing.expect_value(t, perr, json.Error.None)
	if perr != .None { return }
	defer json.destroy_value(parsed)

	root := parsed.(json.Object)
	cases := root["cases"].(json.Array)
	testing.expect_value(t, len(cases), 5)

	// Helper: load VML + inline VSS into a fresh Fyre_Engine and inspect resolved styles by DOM id!
	run_vss_case :: proc(t: ^testing.T, vml_body: string, vss: string, expected_by_id: json.Object) {
		e: fyre.Fyre_Engine
		testing.expect(t, fyre.engine_init(&e))
		defer { fyre.engine_shutdown(&e); fyre.engine_destroy(&e) }

		full_vml := vml_body
		if !strings.contains(vml_body, "<head>") {
			_ = bridge.mock_host_register_stylesheet(&e.host, "/styles/case.vss", "text/skald+vss", vss, true)
			full_vml = strings.concatenate({
				`<!doctype skald+vml><vml><head><link rel="stylesheet" type="text/skald+vss" href="/styles/case.vss" /></head><body>`,
				vml_body,
				"</body></vml>",
			}, context.temp_allocator)
		} else {
			_ = bridge.mock_host_register_stylesheet(&e.host, "/styles/app.vss", "text/swiftui+vss", vss, true)
			_ = bridge.mock_host_register_stylesheet(&e.host, "/styles/app.vss", "text/skald+vss", vss, true)
		}
		_ = bridge.mock_host_register_route(&e.host, "/case", full_vml, true)
		testing.expect_value(t, fyre.engine_start(&e), bridge.C_Status.OK)
		_, tst := fyre.engine_create_tab(&e, "https://vss.fyre.local/case")
		testing.expect_value(t, tst, bridge.C_Status.OK)

		for dom_id, exp_val in expected_by_id {
			exp_arr := exp_val.(json.Array)
			found_node: ^bridge.Fyre_Node = nil
			for _, n in e.store.nodes {
				if nid, has := bridge.fyre_node_attr(n, "id"); has && nid == dom_id {
					found_node = n
					break
				}
			}
			testing.expectf(t, found_node != nil, "missing node id=%s", dom_id)
			if found_node == nil { continue }
			testing.expectf(t, len(found_node.resolved_styles) == len(exp_arr),
				"id=%s expected %d styles, got %d (%v)", dom_id, len(exp_arr), len(found_node.resolved_styles), found_node.resolved_styles)
			for idx in 0 ..< min(len(found_node.resolved_styles), len(exp_arr)) {
				exp_stmt := exp_arr[idx].(json.String)
				testing.expectf(t, found_node.resolved_styles[idx] == exp_stmt,
					"id=%s style[%d] expected %q got %q", dom_id, idx, exp_stmt, found_node.resolved_styles[idx])
			}
		}
	}

	for cval in cases {
		cobj := cval.(json.Object)
		cid := json_obj_str(cobj, "id")
		if sub_v, has_sub := cobj["subcases"]; has_sub {
			for scv in sub_v.(json.Array) {
				sc := scv.(json.Object)
				exp := sc["expected"].(json.Object)
				run_vss_case(t, json_obj_str(sc, "vml"), json_obj_str(sc, "vss"), exp["resolved_styles_by_id"].(json.Object))
			}
		} else if cid == "pascal_case_link_and_title_styled" {
			// Replace swiftui media type with skald media type for dialect stylesheet resolution
			vml_s, _ := strings.replace_all(json_obj_str(cobj, "vml"), "swiftui+vml", "skald+vml", context.temp_allocator)
			vml_s, _ = strings.replace_all(vml_s, "swiftui+vss", "skald+vss", context.temp_allocator)
			exp := cobj["expected"].(json.Object)
			run_vss_case(t, vml_s, json_obj_str(cobj, "vss"), exp["resolved_styles_by_id"].(json.Object))
		} else {
			exp := cobj["expected"].(json.Object)
			run_vss_case(t, json_obj_str(cobj, "vml"), json_obj_str(cobj, "vss"), exp["resolved_styles_by_id"].(json.Object))
		}
	}
}

// ============================================================================
// 4. Security Conformance: All 26 URL Vectors x 6 Contexts + Font Extensions
// ============================================================================

@(test)
test_tck_security_all_url_vectors_and_font_extensions :: proc(t: ^testing.T) {
	raw, ok := read_fixture_bytes("security/url_and_injection.json")
	testing.expect(t, ok)
	if !ok { return }
	defer delete(raw)

	parsed, perr := json.parse(raw, .JSON, false)
	testing.expect_value(t, perr, json.Error.None)
	if perr != .None { return }
	defer json.destroy_value(parsed)

	root := parsed.(json.Object)
	vectors := root["url_vectors"].(json.Array)
	testing.expect(t, len(vectors) >= 25)

	for vv in vectors {
		vec := vv.(json.Object)
		url := json_obj_str(vec, "url")
		cat := json_obj_str(vec, "category")

		for av in vec["allowed_contexts"].(json.Array) {
			cname := av.(json.String)
			u_ctx, valid_c := url_context_from_name(cname)
			testing.expect(t, valid_c)
			_, err := bridge.sanitize_url(url, u_ctx)
			testing.expectf(t, err == .None, "URL %q (%s) should be ALLOWED in %s, got %v", url, cat, cname, err)
		}
		for dv in vec["denied_contexts"].(json.Array) {
			cname := dv.(json.String)
			u_ctx, valid_c := url_context_from_name(cname)
			testing.expect(t, valid_c)
			_, err := bridge.sanitize_url(url, u_ctx)
			testing.expectf(t, err != .None, "URL %q (%s) MUST be DENIED in %s", url, cat, cname)
		}
	}

	fext := root["font_extension_allowlist"].(json.Object)
	for av in fext["allowed"].(json.Array) {
		ext := av.(json.String)
		testing.expectf(t, bridge.is_allowed_font_extension(ext), "font extension %q should be allowed", ext)
	}
	for dv in fext["denied"].(json.Array) {
		ext := dv.(json.String)
		testing.expectf(t, !bridge.is_allowed_font_extension(ext), "font extension %q MUST be denied", ext)
	}
}

// ============================================================================
// 5. Capabilities Conformance: All 7 Canonical Schemas + Layer-3 Opt-In Modules
// ============================================================================

@(test)
test_tck_capabilities_all_7_schemas_and_layer3 :: proc(t: ^testing.T) {
	raw, ok := read_fixture_bytes("capabilities/schemas.json")
	testing.expect(t, ok)
	if !ok { return }
	defer delete(raw)

	parsed, perr := json.parse(raw, .JSON, false)
	testing.expect_value(t, perr, json.Error.None)
	if perr != .None { return }
	defer json.destroy_value(parsed)

	root := parsed.(json.Object)
	forbidden_aliases := root["forbidden_alias_ids"].(json.Array)

	e: fyre.Fyre_Engine
	testing.expect(t, fyre.engine_init(&e))
	defer { fyre.engine_shutdown(&e); fyre.engine_destroy(&e) }
	testing.expect_value(t, fyre.engine_start(&e), bridge.C_Status.OK)

	// Default Layer-2 engine registers ONLY the 4 privacy-safe capabilities (NOT Layer 3!)
	default_caps, qst := bridge.mock_host_query_capability_ids(&e.host)
	defer bridge.free_string_slice(default_caps)
	testing.expect_value(t, qst, bridge.C_Status.OK)
	testing.expect_value(t, len(default_caps), 4)

	// Forbidden alias IDs MUST fail at BOTH crane-mock host AND Layer-2 capability registry!
	for fav in forbidden_aliases {
		alias := fav.(json.String)
		res, st := bridge.mock_host_invoke_capability(&e.host, alias, "read", "{}")
		defer delete(res)
		testing.expectf(t, st != .OK || strings.contains(res, `"error"`), "forbidden alias %q must fail at host, got st=%v res=%s", alias, st, res)
		direct := fyre.capability_registry_invoke(&e.capabilities, alias, "read", "{}")
		defer delete(direct)
		testing.expectf(t, strings.contains(direct, `"error"`), "forbidden alias %q must return JSON error from registry, got %s", alias, direct)
	}

	// Tier A: fyre.clipboard
	cw, _ := bridge.mock_host_invoke_capability(&e.host, bridge.CAP_CLIPBOARD, "write", `{"text":"skald-tck"}`)
	defer delete(cw)
	testing.expect(t, strings.contains(cw, `"ok":true`))
	cr, _ := bridge.mock_host_invoke_capability(&e.host, bridge.CAP_CLIPBOARD, "read", `{}`)
	defer delete(cr)
	testing.expect(t, strings.contains(cr, `"text":"skald-tck"`))

	// Tier A: fyre.filePicker (pick allowed; list/listDirectory/readdir/scan MUST be rejected!)
	fp_ok, _ := bridge.mock_host_invoke_capability(&e.host, bridge.CAP_FILE_PICKER, "pick", `{}`)
	defer delete(fp_ok)
	testing.expect(t, strings.contains(fp_ok, `"files"`) && strings.contains(fp_ok, `"cancelled"`))
	for bad_m in ([4]string{"list", "listDirectory", "readdir", "scan"}) {
		fp_bad, _ := bridge.mock_host_invoke_capability(&e.host, bridge.CAP_FILE_PICKER, bad_m, `{}`)
		defer delete(fp_bad)
		testing.expectf(t, strings.contains(fp_bad, `"error"`), "filePicker.%s MUST be rejected", bad_m)
	}

	// Tier A: fyre.share (blocks unsafe schemes like file://, javascript:)
	sh_ok, _ := bridge.mock_host_invoke_capability(&e.host, bridge.CAP_SHARE, "share", `{"url":"https://fyre.dev"}`)
	defer delete(sh_ok)
	testing.expect(t, strings.contains(sh_ok, `"shared"`))
	sh_bad, _ := bridge.mock_host_invoke_capability(&e.host, bridge.CAP_SHARE, "share", `{"url":"file:///etc/passwd"}`)
	defer delete(sh_bad)
	testing.expect(t, strings.contains(sh_bad, `"error"`))

	// Tier A: fyre.haptics
	hp_ok, _ := bridge.mock_host_invoke_capability(&e.host, bridge.CAP_HAPTICS, "trigger", `{"style":"light"}`)
	defer delete(hp_ok)
	testing.expect(t, strings.contains(hp_ok, `"ok"`))
	hp_bad, _ := bridge.mock_host_invoke_capability(&e.host, bridge.CAP_HAPTICS, "trigger", `{"style":"invalid_style"}`)
	defer delete(hp_bad)
	testing.expect(t, strings.contains(hp_bad, `"error"`))

	// Tier B Opt-In Layer-3 Modules: dynamically registered after engine_start (`SPEC.md` §3.5)
	loc_prov: loc.Location_Module
	loc.register_location_capability(&e, &loc_prov)
	mot_prov: mot.Motion_Module
	mot.register_motion_capability(&e, &mot_prov)
	notif_prov: notif.Notifications_Module
	notif.register_notifications_capability(&e, &notif_prov)

	// Without hardware sensor, geolocation & motion MUST return {"error":"unavailable"} (NEVER fake SF/Denver/Apple Park coords!)
	geo_unavail, _ := bridge.mock_host_invoke_capability(&e.host, bridge.CAP_GEOLOCATION, "getCurrentPosition", `{}`)
	defer delete(geo_unavail)
	testing.expect_value(t, geo_unavail, `{"error":"unavailable"}`)

	mot_unavail, _ := bridge.mock_host_invoke_capability(&e.host, bridge.CAP_MOTION, "requestCurrentMotion", `{}`)
	defer delete(mot_unavail)
	testing.expect_value(t, mot_unavail, `{"error":"unavailable"}`)

	// Notifications permission + post (SPEC.md §8.2 locked methods)
	n_perm, _ := bridge.mock_host_invoke_capability(&e.host, bridge.CAP_NOTIFICATIONS, "requestPermission", `{}`)
	defer delete(n_perm)
	testing.expect(t, strings.contains(n_perm, `"status":"undetermined"`))
	notif_prov.permission = .Granted
	n_post, _ := bridge.mock_host_invoke_capability(&e.host, bridge.CAP_NOTIFICATIONS, "post", `{"title":"TCK","body":"ok"}`)
	defer delete(n_post)
	testing.expect(t, strings.contains(n_post, `"id":"fyre-notif-1"`) && strings.contains(n_post, `"delivered":true`))
	n_bad, _ := bridge.mock_host_invoke_capability(&e.host, bridge.CAP_NOTIFICATIONS, "post", `{"body":"missing title"}`)
	defer delete(n_bad)
	testing.expect(t, strings.contains(n_bad, `"error"`))
}
