package main

// Minimal Layer-2-Only Fyre Skald Starter App (~100 LOC)
// Proves clean Layer-2-only embedding (`fyre:bridge` + `fyre:skald` — ZERO Layer-3 privacy modules)
// with a custom registered VML element (`<HeroBanner>`) and live incremental RenderOps.

import "core:c"
import "core:fmt"
import "core:os"
import bridge "fyre:bridge"
import fyre "fyre:skald"
import sk "gui:skald"

when ODIN_OS == .Darwin {
	foreign import libc "system:c"
	@(default_calling_convention = "c")
	foreign libc {
		setenv :: proc(name: cstring, value: cstring, overwrite: c.int) -> c.int ---
	}
}

STARTER_VML :: `<!doctype skald+vml>
<vml>
<head>
  <title>Fyre Skald Starter</title>
</head>
<body>
  <Col style="padding(24); spacing(14);">
    <HeroBanner title="Hello from Fyre Skald!" subtitle="Minimal Layer-2-only Odin + Vulkan + SDL3 client backed by crane-mock v0.3.0" />
    <Row style="spacing(10);">
      <Button id="ping-btn" variant="primary" title="Emit Incremental Diff" />
      <Text id="ping-label">Clicks: 0</Text>
    </Row>
  </Col>
</body>
</vml>
`

Starter_State :: struct {
	engine: ^fyre.Fyre_Engine,
	clicks: int,
}

g_starter: ^Starter_State

hero_banner_builder :: proc(
	_: rawptr,
	node: ^bridge.Fyre_Node,
	_: ^fyre.Resolved_Style,
	ctx: ^sk.Ctx(fyre.Fyre_Skald_Msg),
) -> (sk.View, string, bool) {
	th := ctx.theme
	ttl, _ := bridge.fyre_node_attr(node, "title")
	sub, _ := bridge.fyre_node_attr(node, "subtitle")
	return sk.col(
		sk.text(ttl, th.color.fg, th.font.size_xl, font = sk.font_bold(ctx.renderer) if ctx.renderer != nil else 0),
		sk.text(sub, th.color.fg_muted, th.font.size_sm),
		spacing = 6, padding = 16, bg = th.color.surface, radius = th.radius.md,
	), "", true
}

starter_input_hook :: proc(user: rawptr, tab_id: bridge.Tab_ID, ev: bridge.Input_Event) {
	st := (^Starter_State)(user)
	if st == nil { return }
	act, is_act := ev.(bridge.Input_Activate)
	if !is_act { return }
	node, ok := bridge.node_store_get(&st.engine.store, act.node_id)
	if !ok { return }
	if dom_id, has := bridge.fyre_node_attr(node, "id"); has && dom_id == "ping-btn" {
		st.clicks += 1
		for _, n in st.engine.store.nodes {
			if nid, h := bridge.fyre_node_attr(n, "id"); h && nid == "ping-label" && len(n.child_ids) > 0 {
				ops := [1]bridge.Render_Op{
					bridge.Render_Op_Set_Text{node_id = n.child_ids[0], text = fmt.tprintf("Clicks: %d", st.clicks)},
				}
				_ = bridge.mock_host_emit_ops(&st.engine.host, tab_id, ops[:])
				break
			}
		}
	}
}

main :: proc() {
	when ODIN_OS == .Darwin {
		_ = setenv("DYLD_FALLBACK_LIBRARY_PATH", "/opt/homebrew/lib:/usr/local/lib", 0)
		_ = setenv("VK_ICD_FILENAMES", "/opt/homebrew/etc/vulkan/icd.d/MoltenVK_icd.json", 0)
	}

	engine: fyre.Fyre_Engine
	if !fyre.engine_init(&engine) { os.exit(1) }
	defer { fyre.engine_shutdown(&engine); fyre.engine_destroy(&engine) }

	st := Starter_State{engine = &engine}
	_ = fyre.element_registry_register(
		&engine.registry,
		bridge.Element_Definition_Spec{tag_name = "HeroBanner"},
		&engine.diagnostics,
		false,
		hero_banner_builder,
	)
	_ = bridge.mock_host_register_route(&engine.host, "/", STARTER_VML, true)
	bridge.mock_host_set_input_hook(&engine.host, starter_input_hook, &st)

	if fyre.engine_start(&engine) != .OK { os.exit(1) }
	if _, cst := fyre.engine_create_tab(&engine, "https://starter.fyre.local/"); cst != .OK { os.exit(1) }

	for a in os.args[1:] {
		if a == "--check" {
			if bridge.node_store_count(&engine.store) == 0 || !fyre.element_registry_has(&engine.registry, "HeroBanner") {
				fmt.eprintln("[starter] FAIL")
				os.exit(1)
			}
			fmt.printf("[starter] PASS: Layer-2-only app healthy (nodes=%d, custom=<HeroBanner>)\n",
				bridge.node_store_count(&engine.store))
			return
		}
	}

	g_starter = &st
	sk.run(sk.App(^Starter_State, fyre.Fyre_Skald_Msg){
		title  = "Fyre Skald Starter",
		size   = {760, 420},
		theme  = sk.theme_dark(),
		init   = proc() -> ^Starter_State { return g_starter },
		update = proc(s: ^Starter_State, msg: fyre.Fyre_Skald_Msg) -> (^Starter_State, sk.Command(fyre.Fyre_Skald_Msg)) {
			fyre.engine_handle_ui_msg(s.engine, msg)
			return s, {}
		},
		view   = proc(s: ^Starter_State, ctx: ^sk.Ctx(fyre.Fyre_Skald_Msg)) -> sk.View {
			return fyre.engine_render_document(s.engine, ctx, 720, 420)
		},
	})
}
