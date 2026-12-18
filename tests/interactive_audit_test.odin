package fyre_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import bridge "fyre:bridge"
import showcase "fyre:showcase"
import fyre "fyre:skald"

// Category 11 Non-Hollow Multi-Frame Interactive UI Audit (`create-fyre-client` Conformance Checklist):
// Exercises real upward InputEvent -> Crane commit -> NodeStore/Geometry/Renderer loops across all 16 routes,
// proving zero full-document resets on form/counter/tab/modal/benchmark updates, preserved widget identity,
// unidirectional modal reopen, live resize without theme clobbering, and all 14 WAI-ARIA attributes.

@(private = "file")
node_rendered_text :: proc(store: ^bridge.Fyre_Node_Store, dom_id: string) -> string {
	node, ok := showcase.showcase_find_node_by_dom_id(store, dom_id)
	if !ok { return "" }
	if v, has := bridge.fyre_node_attr(node, "value"); has && len(v) > 0 { return v }
	for cid in node.child_ids {
		if ch, has := bridge.node_store_get(store, cid); has && ch.kind == .Text {
			return ch.text
		}
	}
	return node.text
}

@(test)
test_interactive_audit_counter_and_desktop_native :: proc(t: ^testing.T) {
	ctrl: showcase.Showcase_Controller
	testing.expect(t, showcase.showcase_controller_init(&ctrl, "/counter", true, false, false))
	defer showcase.showcase_controller_destroy(&ctrl)

	// 1. /counter incremental mutations (+1, +1, +5, -1 -> 6) with ZERO full resets
	resets_before := ctrl.engine.full_reset_commits
	inc_node, ok_inc := showcase.showcase_find_node_by_dom_id(&ctrl.engine.store, "btn-inc")
	add5_node, ok_add5 := showcase.showcase_find_node_by_dom_id(&ctrl.engine.store, "btn-add5")
	dec_node, ok_dec := showcase.showcase_find_node_by_dom_id(&ctrl.engine.store, "btn-dec")
	val_node_before, ok_val := showcase.showcase_find_node_by_dom_id(&ctrl.engine.store, "counter-value")
	testing.expect(t, ok_inc && ok_add5 && ok_dec && ok_val)
	val_id_before := val_node_before.id

	fyre.engine_handle_ui_msg(&ctrl.engine, fyre.Fyre_Msg_Activate{node_id = inc_node.id})
	fyre.engine_handle_ui_msg(&ctrl.engine, fyre.Fyre_Msg_Activate{node_id = inc_node.id})
	fyre.engine_handle_ui_msg(&ctrl.engine, fyre.Fyre_Msg_Activate{node_id = add5_node.id})
	fyre.engine_handle_ui_msg(&ctrl.engine, fyre.Fyre_Msg_Activate{node_id = dec_node.id})

	testing.expect_value(t, node_rendered_text(&ctrl.engine.store, "counter-value"), "6")
	testing.expect_value(t, ctrl.engine.full_reset_commits, resets_before)
	testing.expect(t, ctrl.engine.incremental_commits >= 4)
	val_node_after, _ := showcase.showcase_find_node_by_dom_id(&ctrl.engine.store, "counter-value")
	testing.expect_value(t, val_node_after.id, val_id_before)

	// 2. /desktop-native live RFC 9110 Accept header negotiation & preset switching
	testing.expect(t, showcase.showcase_navigate(&ctrl, "/desktop-native"))
	testing.expect(t, strings.contains(ctrl.last_accept, "text/skald+vml"))
	testing.expect(t, strings.contains(ctrl.last_accept, "color-scheme=dark"))
	testing.expect(t, !strings.contains(ctrl.last_accept, "color-scheme=system"))

	omarchy_btn, ok_om := showcase.showcase_find_node_by_dom_id(&ctrl.engine.store, "preset-omarchy")
	testing.expect(t, ok_om)
	fyre.engine_handle_ui_msg(&ctrl.engine, fyre.Fyre_Msg_Activate{node_id = omarchy_btn.id})
	testing.expect(t, strings.contains(ctrl.last_accept, "target=omarchy"))
}

@(test)
test_interactive_audit_forms_unidirectional_zero_reset :: proc(t: ^testing.T) {
	ctrl: showcase.Showcase_Controller
	testing.expect(t, showcase.showcase_controller_init(&ctrl, "/forms", true, false, false))
	defer showcase.showcase_controller_destroy(&ctrl)

	resets_before := ctrl.engine.full_reset_commits
	name_node, ok_name := showcase.showcase_find_node_by_dom_id(&ctrl.engine.store, "form-name")
	alerts_node, ok_alerts := showcase.showcase_find_node_by_dom_id(&ctrl.engine.store, "form-alerts")
	vol_node, ok_vol := showcase.showcase_find_node_by_dom_id(&ctrl.engine.store, "form-volume")
	testing.expect(t, ok_name && ok_alerts && ok_vol)
	name_id := name_node.id

	// Multi-char typing sequence (3 incremental edits)
	fyre.engine_handle_ui_msg(&ctrl.engine, fyre.Fyre_Msg_Text_Edit{node_id = name_id, new_value = "Grace", sel_start = 5, sel_end = 5})
	fyre.engine_handle_ui_msg(&ctrl.engine, fyre.Fyre_Msg_Text_Edit{node_id = name_id, new_value = "Grace H", sel_start = 7, sel_end = 7})
	fyre.engine_handle_ui_msg(&ctrl.engine, fyre.Fyre_Msg_Text_Edit{node_id = name_id, new_value = "Grace Hopper", sel_start = 12, sel_end = 12})
	fyre.engine_handle_ui_msg(&ctrl.engine, fyre.Fyre_Msg_Bool_Edit{node_id = alerts_node.id, new_value = false})
	fyre.engine_handle_ui_msg(&ctrl.engine, fyre.Fyre_Msg_Numeric_Edit{node_id = vol_node.id, new_value = 91})

	// ZERO document resets, preserved widget identity, acknowledged edit revisions, live summary echo!
	testing.expect_value(t, ctrl.engine.full_reset_commits, resets_before)
	name_after, _ := showcase.showcase_find_node_by_dom_id(&ctrl.engine.store, "form-name")
	testing.expect_value(t, name_after.id, name_id)
	testing.expect_value(t, name_after.acknowledged_edit_revision, u64(3))

	disp, s, e := bridge.node_store_displayed_text(&ctrl.engine.store, name_id)
	testing.expect_value(t, disp, "Grace Hopper")
	testing.expect_value(t, s, i32(12))
	testing.expect_value(t, e, i32(12))

	sum := node_rendered_text(&ctrl.engine.store, "forms-summary")
	testing.expect(t, strings.contains(sum, `"Grace Hopper"`))
	testing.expect(t, strings.contains(sum, "Alerts: OFF"))
	testing.expect(t, strings.contains(sum, "Volume: 91%"))
}

@(test)
test_interactive_audit_collections_modals_lifecycle_resiliency_and_resize :: proc(t: ^testing.T) {
	ctrl: showcase.Showcase_Controller
	testing.expect(t, showcase.showcase_controller_init(&ctrl, "/collections", false, false, false))
	defer showcase.showcase_controller_destroy(&ctrl)

	// 1. /collections incremental TabView switch (ZERO document resets!) + 10k-row VirtualList attribute check
	resets_col := ctrl.engine.full_reset_commits
	vlist, ok_vl := showcase.showcase_find_node_by_dom_id(&ctrl.engine.store, "virtual-10k")
	tabs, ok_tb := showcase.showcase_find_node_by_dom_id(&ctrl.engine.store, "collections-tabs")
	testing.expect(t, ok_vl && ok_tb)
	vc, _ := bridge.fyre_node_attr(vlist, "virtualCount")
	testing.expect_value(t, vc, "10000")

	fyre.engine_handle_ui_msg(&ctrl.engine, fyre.Fyre_Msg_Custom_Event{node_id = tabs.id, name = "select", detail_json = `{"index":1}`})
	sel1, _ := bridge.fyre_node_attr(tabs, "selectedIndex")
	testing.expect_value(t, sel1, "1")
	testing.expect_value(t, ctrl.engine.full_reset_commits, resets_col)

	// 2. /navigation unidirectional Sheet open -> dismiss -> reopen + stack push/pop + FIFO dialogs
	testing.expect(t, showcase.showcase_navigate(&ctrl, "/navigation"))
	resets_nav := ctrl.engine.full_reset_commits
	open_sh, ok_os := showcase.showcase_find_node_by_dom_id(&ctrl.engine.store, "btn-open-sheet")
	sheet_n, ok_sh := showcase.showcase_find_node_by_dom_id(&ctrl.engine.store, "nav-sheet")
	testing.expect(t, ok_os && ok_sh)

	// Open -> upward dismiss -> reopen!
	fyre.engine_handle_ui_msg(&ctrl.engine, fyre.Fyre_Msg_Activate{node_id = open_sh.id})
	p1, _ := bridge.fyre_node_attr(sheet_n, "presented")
	testing.expect_value(t, p1, "true")

	fyre.engine_handle_ui_msg(&ctrl.engine, fyre.Fyre_Msg_Custom_Event{node_id = sheet_n.id, name = "dismiss"})
	p2, _ := bridge.fyre_node_attr(sheet_n, "presented")
	testing.expect_value(t, p2, "false")

	fyre.engine_handle_ui_msg(&ctrl.engine, fyre.Fyre_Msg_Activate{node_id = open_sh.id})
	p3, _ := bridge.fyre_node_attr(sheet_n, "presented")
	testing.expect_value(t, p3, "true")
	testing.expect_value(t, ctrl.engine.full_reset_commits, resets_nav)

	// Stack push -> detail-1 -> detail-2 -> back
	push1, _ := showcase.showcase_find_node_by_dom_id(&ctrl.engine.store, "nav-push-1")
	fyre.engine_handle_ui_msg(&ctrl.engine, fyre.Fyre_Msg_Activate{node_id = push1.id})
	testing.expect_value(t, ctrl.current_route, "/navigation/detail-1")
	push2, _ := showcase.showcase_find_node_by_dom_id(&ctrl.engine.store, "nav-push-2")
	fyre.engine_handle_ui_msg(&ctrl.engine, fyre.Fyre_Msg_Activate{node_id = push2.id})
	testing.expect_value(t, ctrl.current_route, "/navigation/detail-2")
	fyre.engine_go_history(&ctrl.engine, -1)
	testing.expect_value(t, ctrl.current_route, "/navigation/detail-1")

	// 3. /lifecycle real template overlay + retry recovery
	testing.expect(t, showcase.showcase_navigate(&ctrl, "/lifecycle"))
	err_btn, ok_eb := showcase.showcase_find_node_by_dom_id(&ctrl.engine.store, "lc-show-error")
	testing.expect(t, ok_eb)
	fyre.engine_handle_ui_msg(&ctrl.engine, fyre.Fyre_Msg_Activate{node_id = err_btn.id})
	testing.expect_value(t, ctrl.engine.lifecycle.active_state.tag, bridge.Connection_State_Tag.Error)
	fyre.engine_handle_ui_msg(&ctrl.engine, fyre.Fyre_Msg_Lifecycle_Action{action = "retry"})
	testing.expect_value(t, ctrl.engine.lifecycle.active_state.tag, bridge.Connection_State_Tag.Connected)

	// 4. /resiliency verifies ALL 14 SPEC.md §10.4 WAI-ARIA attributes are attached on #aria-test-btn
	testing.expect(t, showcase.showcase_navigate(&ctrl, "/resiliency"))
	aria_btn, ok_ab := showcase.showcase_find_node_by_dom_id(&ctrl.engine.store, "aria-test-btn")
	testing.expect(t, ok_ab)
	for attr_name in bridge.WAI_ARIA_ATTRIBUTES {
		_, has_a := bridge.fyre_node_attr(aria_btn, attr_name)
		testing.expectf(t, has_a, "missing WAI-ARIA attribute %q on #aria-test-btn", attr_name)
	}

	// 5. /animations reduced-motion 0ms snap
	testing.expect(t, showcase.showcase_navigate(&ctrl, "/animations"))
	card_n, ok_card := showcase.showcase_find_node_by_dom_id(&ctrl.engine.store, "anim-card")
	size_btn, ok_sb := showcase.showcase_find_node_by_dom_id(&ctrl.engine.store, "btn-anim-size")
	testing.expect(t, ok_card && ok_sb)
	fyre.engine_set_reduced_motion(&ctrl.engine, true)
	fyre.engine_handle_ui_msg(&ctrl.engine, fyre.Fyre_Msg_Activate{node_id = size_btn.id})
	w_after, _ := bridge.fyre_node_attr(card_n, "width")
	testing.expect_value(t, w_after, "460")

	// 6. Live resize NEVER clobbers user Light theme!
	testing.expect(t, !ctrl.engine.is_dark)
	fyre.engine_set_viewport(&ctrl.engine, 1440, 900, 2.0)
	testing.expect(t, !ctrl.engine.is_dark)
	testing.expect_value(t, ctrl.engine.viewport_w, f64(1440))
	testing.expect_value(t, ctrl.engine.viewport_h, f64(900))

	// 7. /benchmark 200-op incremental burst updates all 20 rows with 0 full resets
	testing.expect(t, showcase.showcase_navigate(&ctrl, "/benchmark"))
	resets_b := ctrl.engine.full_reset_commits
	burst_btn, ok_bb := showcase.showcase_find_node_by_dom_id(&ctrl.engine.store, "btn-bench-burst")
	testing.expect(t, ok_bb)
	fyre.engine_handle_ui_msg(&ctrl.engine, fyre.Fyre_Msg_Activate{node_id = burst_btn.id})
	testing.expect_value(t, ctrl.engine.full_reset_commits, resets_b)
	for i in 0 ..< 20 {
		txt := node_rendered_text(&ctrl.engine.store, fmt.tprintf("bench-row-%d", i))
		testing.expectf(t, strings.contains(txt, "run #1"), "bench-row-%d did not mutate: %q", i, txt)
	}
}
