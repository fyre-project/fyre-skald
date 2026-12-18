package fyre_skald

import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"
import bridge "fyre:bridge"
import sk "gui:skald"

@(test)
test_boot_frozen_manifest_and_reserved_envelope_tags :: proc(t: ^testing.T) {
	e: Fyre_Engine
	testing.expect(t, engine_init(&e))
	defer engine_destroy(&e)

	// 1. All 9 exact lowercase reserved envelope tags MUST fail with FYRE-TAG-004
	for reserved in bridge.RESERVED_ENVELOPE_TAGS {
		st := element_registry_register(&e.registry, bridge.Element_Definition_Spec{tag_name = reserved}, &e.diagnostics)
		testing.expect_value(t, st, bridge.C_Status.Invalid_Argument)
	}
	testing.expect(t, diagnostics_count_code(&e.diagnostics, bridge.DIAG_TAG_RESERVED_ENVELOPE) >= 9)

	// 2. PascalCase <Link>, <Title>, <Template> are already registered & valid!
	testing.expect(t, element_registry_has(&e.registry, "Link"))
	testing.expect(t, element_registry_has(&e.registry, "Title"))
	testing.expect(t, element_registry_has(&e.registry, "Template"))

	// 3. Register a custom NativeFunction before start
	echo_fn :: proc(_: rawptr, _: bridge.Tab_ID, _: bridge.Node_ID, arg: string, alloc: runtime.Allocator) -> string {
		return strings.clone(arg, alloc)
	}
	testing.expect_value(t, element_registry_register_native_function(&e.registry, "skaldEcho", echo_fn), bridge.C_Status.OK)

	// 4. Start freezes manifest and registers with crane-mock
	testing.expect_value(t, engine_start(&e), bridge.C_Status.OK)
	testing.expect(t, element_registry_is_frozen(&e.registry))

	// Post-start element registration MUST fail (boot-frozen!)
	st_after := element_registry_register(&e.registry, bridge.Element_Definition_Spec{tag_name = "LateWidget"})
	testing.expect_value(t, st_after, bridge.C_Status.Invalid_Argument)

	// 5. Query DialectManifest back from crane-mock via CRANE_QUERY_DIALECT_MANIFEST (14)
	m, qst := bridge.mock_host_query_dialect_manifest(&e.host)
	defer bridge.dialect_manifest_destroy(&m)
	testing.expect_value(t, qst, bridge.C_Status.OK)
	testing.expect_value(t, m.dialect, "skald")
	testing.expect_value(t, m.content_type, "text/skald+vml")
	testing.expect_value(t, m.vss_media_type, "text/skald+vss")
	testing.expect(t, len(m.elements) >= 60)
	testing.expect(t, len(m.modifiers) >= 35)
	testing.expect_value(t, len(m.capability_ids), 4)

	// 6. Invoke NativeFunction through C ABI hook on an active tab
	tid, tst := engine_create_tab(&e, "https://skald.fyre.local/counter")
	testing.expect_value(t, tst, bridge.C_Status.OK)
	res, nst := bridge.mock_host_invoke_native_function(&e.host, tid, 1, "skaldEcho", `{"ping":1}`)
	defer delete(res)
	testing.expect_value(t, nst, bridge.C_Status.OK)
	testing.expect_value(t, res, `{"ping":1}`)
}

@(test)
test_modifier_parser_dos_budgets_attr_context_and_supports_probe :: proc(t: ^testing.T) {
	p: Modifier_Parser
	modifier_parser_init(&p)
	defer modifier_parser_destroy(&p)

	diag: Diagnostics_Hub
	diagnostics_hub_init(&diag)
	defer diagnostics_hub_destroy(&diag)

	th := sk.theme_dark()

	// 1. Oversized > 32 KiB rejected before lexing & bypasses LRU (`FYRE-MOD-004`)
	huge := strings.repeat("a", MOD_MAX_STYLE_BYTES + 16)
	defer delete(huge)
	r_huge := modifier_parser_parse(&p, huge, &diag)
	defer parsed_style_result_destroy(&r_huge, context.allocator)
	testing.expect(t, r_huge.budget_error)
	testing.expect(t, diagnostics_count_code(&diag, bridge.DIAG_MOD_SYNTAX_OR_BUDGET) >= 1)

	// 2. Disallowed `$`-prefixed two-way binding syntax rejected (`FYRE-MOD-004`)
	r_dollar := modifier_parser_parse(&p, ".sheet($open)", &diag)
	defer parsed_style_result_destroy(&r_dollar, context.allocator)
	testing.expect(t, r_dollar.syntax_error)

	// 3. Truthful lock-free `@supports` signature probe
	testing.expect(t, probe_supports_modifier(&p, "padding(12)"))
	testing.expect(t, probe_supports_modifier(&p, "shadow(md)"))
	testing.expect(t, !probe_supports_modifier(&p, "nonExistentFutureModifier(42)"))
	testing.expect(t, !probe_supports_modifier(&p, "shadow(bogus)"))

	// 4. One-way `attr()` evaluation + VSS 1.1 §11 context ordering (`FYRE-MOD-003`)
	node := bridge.Fyre_Node{
		id              = 10,
		kind            = .Element,
		tag             = "Text",
		attributes      = make(map[string]string),
		resolved_styles = []string{".bold(); .foregroundStyle(attr(data-accent type(<color>), #38bdf8))"},
	}
	defer delete(node.attributes)
	node.attributes["data-accent"] = "#ff5a1f"

	st := resolve_node_style(&p, &node, .Text, &th, &diag)
	testing.expect(t, st.bold)
	testing.expect(t, st.has_fg)

	// Putting `.bold()` AFTER `.padding(8)` in the same statement triggers `FYRE-MOD-003`
	node.resolved_styles = []string{".padding(8).bold()"}
	_ = resolve_node_style(&p, &node, .Text, &th, &diag)
	testing.expect(t, diagnostics_count_code(&diag, bridge.DIAG_MOD_CONTEXT_VIOLATION) >= 1)

	// 5. LIFO custom modifier override + LRU invalidation
	custom_mod :: proc(_: rawptr, _: []string, s: ^Resolved_Style) -> bool {
		s.has_radius = true
		s.radius = 42
		return true
	}
	gen_before := p.generation
	modifier_parser_register_custom(&p, "skaldBadge", custom_mod)
	testing.expect(t, p.generation > gen_before)
	node.resolved_styles = []string{".skaldBadge()"}
	st2 := resolve_node_style(&p, &node, .View, &th, &diag)
	testing.expect_value(t, st2.radius, f32(42))
}

@(test)
test_canonical_origin_4tier_lifecycle_and_async_disk_cache :: proc(t: ^testing.T) {
	tmp_dir := "/tmp/fyre_skald_test_lifecycle_cache"
	_ = os.remove_all(tmp_dir)
	defer _ = os.remove_all(tmp_dir)

	diag: Diagnostics_Hub
	diagnostics_hub_init(&diag)
	defer diagnostics_hub_destroy(&diag)

	mgr: Lifecycle_Manager
	lifecycle_manager_init(&mgr, tmp_dir)
	defer lifecycle_manager_destroy(&mgr)

	vml_a := `<!doctype skald+vml>
<vml>
  <head>
    <Card template="error" presentation="overlay" title="Origin-A Custom Error"><Text context="errorMessage"/></Card>
  </head>
  <body><Col><Text>Origin A</Text></Col></body>
</vml>`

	ing := lifecycle_manager_ingest_from_vml(&mgr, "https://alpha.example/page", vml_a, &diag)
	testing.expect_value(t, ing, 1)
	lifecycle_manager_flush(&mgr)

	// Same origin hits Tier 1 with custom template
	rec_a, tier_a, ok_a := lifecycle_manager_resolve(&mgr, "https://alpha.example/other", .Error, &diag)
	defer delete(rec_a.vml)
	testing.expect(t, ok_a)
	testing.expect_value(t, tier_a, Lifecycle_Tier.Tier1_Live_Memory)
	testing.expect(t, strings.contains(rec_a.vml, "Origin-A Custom Error"))

	// Different origin MUST NOT bleed Origin-A's template!
	rec_b, tier_b, ok_b := lifecycle_manager_resolve(&mgr, "https://beta.example/page", .Error, &diag)
	defer delete(rec_b.vml)
	testing.expect(t, ok_b)
	testing.expect_value(t, tier_b, Lifecycle_Tier.Tier4_BuiltIn)
	testing.expect(t, !strings.contains(rec_b.vml, "Origin-A Custom Error"))

	// Fresh cold-boot Lifecycle_Manager MUST recover Origin-A from Tier-2 SHA-256 disk cache!
	mgr2: Lifecycle_Manager
	lifecycle_manager_init(&mgr2, tmp_dir)
	defer lifecycle_manager_destroy(&mgr2)

	rec_t2, tier_t2, ok_t2 := lifecycle_manager_resolve(&mgr2, "https://alpha.example/cold", .Error, &diag)
	defer delete(rec_t2.vml)
	testing.expect(t, ok_t2)
	testing.expect_value(t, tier_t2, Lifecycle_Tier.Tier2_Disk_Cache)
	testing.expect(t, strings.contains(rec_t2.vml, "Origin-A Custom Error"))

	// Corrupt disk file MUST emit `FYRE-LIFECYCLE-001` and fall back cleanly to Tier 4
	bad_path := lifecycle_origin_cache_path(tmp_dir, "https://alpha.example", context.temp_allocator)
	_ = os.write_entire_file(bad_path, transmute([]u8)string("{corrupt-json"))
	rec_fb, tier_fb, ok_fb := lifecycle_manager_resolve(&mgr2, "https://alpha.example/corrupt", .Error, &diag)
	defer delete(rec_fb.vml)
	testing.expect(t, ok_fb)
	testing.expect_value(t, tier_fb, Lifecycle_Tier.Tier4_BuiltIn)
	testing.expect(t, diagnostics_count_code(&diag, bridge.DIAG_LIFECYCLE_CACHE) >= 1)
}

@(test)
test_capabilities_security_and_fonts :: proc(t: ^testing.T) {
	e: Fyre_Engine
	testing.expect(t, engine_init(&e))
	defer engine_destroy(&e)
	testing.expect_value(t, engine_start(&e), bridge.C_Status.OK)

	// Clipboard write + read round-trip
	wres, wst := bridge.mock_host_invoke_capability(&e.host, bridge.CAP_CLIPBOARD, "write", `{"text":"Fyre Skald"}`)
	defer delete(wres)
	testing.expect_value(t, wst, bridge.C_Status.OK)
	testing.expect(t, strings.contains(wres, `"ok":true`))

	rres, rst := bridge.mock_host_invoke_capability(&e.host, bridge.CAP_CLIPBOARD, "read", `{}`)
	defer delete(rres)
	testing.expect_value(t, rst, bridge.C_Status.OK)
	testing.expect(t, strings.contains(rres, "Fyre Skald"))

	// FilePicker `list` MUST be forbidden (`SPEC.md` §8.2)
	lres, _ := bridge.mock_host_invoke_capability(&e.host, bridge.CAP_FILE_PICKER, "list", `{}`)
	defer delete(lres)
	testing.expect(t, strings.contains(lres, "forbidden_method"))

	// Share `file://` MUST be rejected
	sbad, _ := bridge.mock_host_invoke_capability(&e.host, bridge.CAP_SHARE, "share", `{"url":"file:///etc/passwd"}`)
	defer delete(sbad)
	testing.expect(t, strings.contains(sbad, "disallowed_url_scheme"))

	// WOFF2 binary font triggers `FYRE-FONT-002`; valid SFNT TTF succeeds
	woff2_bytes := []u8{'w', 'O', 'F', '2', 0, 1, 0, 0}
	ok_w, code_w := font_registry_register_payload(&e.fonts, bridge.Font_Face_Payload{family = "BadWoff", font_bytes = woff2_bytes}, &e.diagnostics)
	testing.expect(t, !ok_w)
	testing.expect_value(t, code_w, bridge.DIAG_FONT_UNDECODED_WOFF)

	ttf_bytes := []u8{0x00, 0x01, 0x00, 0x00, 0, 1, 0, 0}
	ok_t, _ := font_registry_register_payload(&e.fonts, bridge.Font_Face_Payload{family = "GoodTTF", font_bytes = ttf_bytes}, &e.diagnostics)
	testing.expect(t, ok_t)
	testing.expect_value(t, font_registry_count(&e.fonts), 1)
}

when ODIN_DEBUG {
	@(test)
	test_debug_devtools_server_loopback_bearer_origin :: proc(t: ^testing.T) {
		e: Fyre_Engine
		testing.expect(t, engine_init(&e))
		defer engine_destroy(&e)
		testing.expect_value(t, engine_start(&e), bridge.C_Status.OK)

		srv: DevTools_Server
		// Non-loopback bind MUST fail
		testing.expect(t, !devtools_server_start(&srv, &e, bridge.DevTools_Options{enabled = true, host = "0.0.0.0", port = 0}))
		// Loopback bind succeeds
		testing.expect(t, devtools_server_start(&srv, &e, bridge.DevTools_Options{enabled = true, host = "127.0.0.1", port = 0, enable_mcp = true}))
		defer devtools_server_stop(&srv, &e)

		st1, b1 := devtools_server_handle_mcp_request(&srv, &e, "", "", "fyre.getManifest")
		defer delete(b1)
		testing.expect_value(t, st1, 401)

		auth := strings.concatenate({"Bearer ", srv.guard.bearer_token})
		defer delete(auth)
		st2, b2 := devtools_server_handle_mcp_request(&srv, &e, "https://attacker.invalid", auth, "fyre.getManifest")
		defer delete(b2)
		testing.expect_value(t, st2, 403)

		st3, b3 := devtools_server_handle_mcp_request(&srv, &e, "http://127.0.0.1:9222", auth, "fyre.getManifest")
		defer delete(b3)
		testing.expect_value(t, st3, 200)
		testing.expectf(t, strings.contains(b3, `"dialect":"skald"`), "got body=%s", b3)
	}
}
