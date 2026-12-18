package fyre_showcase

import "core:c"
import "core:fmt"
import "core:strings"
import fyre "fyre:skald"
import sk "gui:skald"
import "vendor:sdl3"
import stbi "vendor:stb/image"

Shell_Config :: struct {
	initial_route:  string,
	dark_theme:     bool,
	open_inspector: bool,
}

Shell_Msg_Noop :: struct{}
Shell_Msg_Navigate :: struct { path: string }
Shell_Msg_Back :: struct{}
Shell_Msg_Forward :: struct{}
Shell_Msg_Reload :: struct{}
Shell_Msg_Toggle_Theme :: struct{}
Shell_Msg_Toggle_Inspector :: struct{}
Shell_Msg_Toggle_Reduced_Motion :: struct{}
Shell_Msg_Select_Source_Tab :: struct { tab: Source_Tab }
Shell_Msg_Copy_Source :: struct{}
Shell_Msg_Resize :: struct { state: sk.Window_State }
Shell_Msg_Quit :: struct{}
Shell_Msg_Fyre :: struct { msg: fyre.Fyre_Skald_Msg }

Shell_Msg :: union {
	Shell_Msg_Noop,
	Shell_Msg_Navigate,
	Shell_Msg_Back,
	Shell_Msg_Forward,
	Shell_Msg_Reload,
	Shell_Msg_Toggle_Theme,
	Shell_Msg_Toggle_Inspector,
	Shell_Msg_Toggle_Reduced_Motion,
	Shell_Msg_Select_Source_Tab,
	Shell_Msg_Copy_Source,
	Shell_Msg_Resize,
	Shell_Msg_Quit,
	Shell_Msg_Fyre,
}

Shell_State :: struct {
	ctrl:           ^Showcase_Controller,
	last_win_title: string,
}

Doc_Render_Sub :: struct {
	engine:  ^fyre.Fyre_Engine,
	avail_w: f32,
	avail_h: f32,
}

@(private = "file")
g_shell_ctrl: ^Showcase_Controller
@(private = "file")
g_sdl_window: ^sdl3.Window

fyre_theme :: proc(dark: bool) -> sk.Theme {
	if dark {
		th := sk.theme_dark()
		th.color.bg = sk.rgb(0x0f1115)
		th.color.surface = sk.rgb(0x161920)
		th.color.elevated = sk.rgb(0x20242e)
		th.color.border = sk.rgb(0x2d3340)
		th.color.fg = sk.rgb(0xe6edf3)
		th.color.fg_muted = sk.rgb(0x9aa4b2)
		th.color.primary = sk.rgb(0xd9480f) // WCAG AA >= 4.5:1 with white on_primary
		th.color.on_primary = sk.rgb(0xffffff)
		th.color.selection = sk.rgba(0xea580c55)
		return th
	}
	th := sk.theme_light()
	th.color.bg = sk.rgb(0xffffff)
	th.color.surface = sk.rgb(0xf6f8fa)
	th.color.elevated = sk.rgb(0xffffff)
	th.color.border = sk.rgb(0xd0d7de)
	th.color.fg = sk.rgb(0x1f2328)
	th.color.fg_muted = sk.rgb(0x57606a)
	th.color.primary = sk.rgb(0xc2410c) // WCAG AA 5.18:1 with white on_primary
	th.color.on_primary = sk.rgb(0xffffff)
	th.color.selection = sk.rgba(0xc2410c38)
	return th
}

@(private = "file")
primary_mod :: proc() -> sk.Modifiers {
	when ODIN_OS == .Darwin {
		return {.Super}
	} else {
		return {.Ctrl}
	}
}

@(private = "file")
sync_native_window_title :: proc(state: ^Shell_State) {
	if g_sdl_window == nil || state.ctrl == nil { return }
	info := route_info_for_path(state.ctrl.current_route)
	desired := fmt.tprintf("Fyre Skald Showcase — %s (%s)", info.title, info.path)
	if desired != state.last_win_title {
		cstr := strings.clone_to_cstring(desired, context.temp_allocator)
		_ = sdl3.SetWindowTitle(g_sdl_window, cstr)
		delete(state.last_win_title, state.ctrl.allocator)
		state.last_win_title = strings.clone(desired, state.ctrl.allocator)
	}
}

@(private = "file")
shell_init :: proc() -> Shell_State {
	return Shell_State{ctrl = g_shell_ctrl}
}

@(private = "file")
shell_on_window_open :: proc(w: ^sk.Window) {
	g_sdl_window = w.handle
	if w.handle != nil {
		_ = sdl3.SetWindowMinimumSize(w.handle, c.int(900), c.int(600))
		if g_shell_ctrl != nil {
			info := route_info_for_path(g_shell_ctrl.current_route)
			title := fmt.tprintf("Fyre Skald Showcase — %s (%s)", info.title, info.path)
			_ = sdl3.SetWindowTitle(w.handle, strings.clone_to_cstring(title, context.temp_allocator))
		}
	}
}

@(private = "file")
shell_on_window_resize :: proc(ws: sk.Window_State) -> Shell_Msg {
	return Shell_Msg_Resize{state = ws}
}

@(private = "file")
shell_on_close_request :: proc() -> Shell_Msg {
	return Shell_Msg_Quit{}
}

@(private = "file")
shell_update :: proc(state: Shell_State, msg: Shell_Msg) -> (Shell_State, sk.Command(Shell_Msg)) {
	st := state
	ctrl := st.ctrl
	if ctrl == nil { return st, {} }

	switch m in msg {
	case Shell_Msg_Noop:
	case Shell_Msg_Navigate:
		_ = showcase_navigate(ctrl, m.path)
		sync_native_window_title(&st)
	case Shell_Msg_Back:
		fyre.engine_go_history(&ctrl.engine, -1)
		sync_native_window_title(&st)
	case Shell_Msg_Forward:
		fyre.engine_go_history(&ctrl.engine, 1)
		sync_native_window_title(&st)
	case Shell_Msg_Reload:
		showcase_reload(ctrl)
		sync_native_window_title(&st)
	case Shell_Msg_Toggle_Theme:
		showcase_set_theme(ctrl, !ctrl.engine.is_dark)
	case Shell_Msg_Toggle_Inspector:
		ctrl.show_inspector = !ctrl.show_inspector
	case Shell_Msg_Toggle_Reduced_Motion:
		showcase_toggle_reduced_motion(ctrl)
	case Shell_Msg_Select_Source_Tab:
		ctrl.source_tab = m.tab
	case Shell_Msg_Copy_Source:
		_ = showcase_copy_active_source(ctrl)
	case Shell_Msg_Resize:
		if m.state.size.x > 0 && m.state.size.y > 0 {
			// Live viewport observer (`SPEC.md` §10.5) — NEVER clobbers user Light/Dark theme!
			fyre.engine_set_viewport(&ctrl.engine, f64(m.state.size.x), f64(m.state.size.y), ctrl.engine.scale_factor)
		}
	case Shell_Msg_Fyre:
		fyre.engine_handle_ui_msg(&ctrl.engine, m.msg)
		if dr, is_dlg := m.msg.(fyre.Fyre_Msg_Dialog_Response); is_dlg {
			showcase_record_dialog_response(ctrl, dr.accepted, dr.text)
		}
		sync_native_window_title(&st)
	case Shell_Msg_Quit:
		fyre.engine_shutdown(&ctrl.engine)
		return st, sk.cmd_quit(Shell_Msg)
	}
	return st, {}
}

@(private = "file")
render_doc_subview :: proc(sub: Doc_Render_Sub, ctx: ^sk.Ctx(fyre.Fyre_Skald_Msg)) -> sk.View {
	return fyre.engine_render_document(sub.engine, ctx, sub.avail_w, sub.avail_h)
}

@(private = "file")
wrap_fyre_msg :: proc(m: fyre.Fyre_Skald_Msg) -> Shell_Msg {
	return Shell_Msg_Fyre{msg = m}
}

@(private = "file")
draw_brand_mark :: proc(_: ^u8, p: sk.Canvas_Painter) {
	b := p.bounds
	sx := b.w / 100.0
	sy := b.h / 100.0
	pt :: proc(b: sk.Rect, sx, sy, x, y: f32) -> [2]f32 { return {b.x + x * sx, b.y + y * sy} }
	outer := [5][2]f32{pt(b, sx, sy, 50, 6), pt(b, sx, sy, 84, 52), pt(b, sx, sy, 68, 92), pt(b, sx, sy, 32, 92), pt(b, sx, sy, 16, 52)}
	left_facet := [4][2]f32{pt(b, sx, sy, 50, 6), pt(b, sx, sy, 16, 52), pt(b, sx, sy, 32, 92), pt(b, sx, sy, 50, 64)}
	right_facet := [4][2]f32{pt(b, sx, sy, 50, 6), pt(b, sx, sy, 84, 52), pt(b, sx, sy, 68, 92), pt(b, sx, sy, 50, 64)}
	core := [4][2]f32{pt(b, sx, sy, 50, 34), pt(b, sx, sy, 66, 62), pt(b, sx, sy, 50, 86), pt(b, sx, sy, 34, 62)}
	sk.draw_polygon(p.r, outer[:], sk.rgb(0xea580c), aa = true)
	sk.draw_polygon(p.r, left_facet[:], sk.rgb(0xff5a1f), aa = true)
	sk.draw_polygon(p.r, right_facet[:], sk.rgb(0xf97316), aa = true)
	sk.draw_polygon(p.r, core[:], sk.rgb(0xfbbf24), aa = true)
}

@(private = "file")
build_menu_bar :: proc(ctrl: ^Showcase_Controller, ctx: ^sk.Ctx(Shell_Msg)) -> sk.View {
	mods := primary_mod()
	file_items := make([]sk.Menu_Item(Shell_Msg), 3, context.temp_allocator)
	file_items[0] = {label = "Reload Route", shortcut = {.R, mods}, msg = Shell_Msg_Reload{}}
	file_items[1] = {separator = true}
	file_items[2] = {label = "Quit Fyre Skald", shortcut = {.Q, mods}, msg = Shell_Msg_Quit{}}

	view_items := make([]sk.Menu_Item(Shell_Msg), 4, context.temp_allocator)
	view_items[0] = {label = "Toggle Light / Dark Theme", shortcut = {.T, mods}, msg = Shell_Msg_Toggle_Theme{}, checked = !ctrl.engine.is_dark}
	view_items[1] = {label = "Source Inspector", shortcut = {.I, mods}, msg = Shell_Msg_Toggle_Inspector{}, checked = ctrl.show_inspector}
	view_items[2] = {separator = true}
	view_items[3] = {label = "Prefers Reduced Motion", msg = Shell_Msg_Toggle_Reduced_Motion{}, checked = ctrl.engine.reduced_motion}

	nav_items := make([]sk.Menu_Item(Shell_Msg), 4, context.temp_allocator)
	nav_items[0] = {label = "Back", shortcut = {.Left_Bracket, mods}, msg = Shell_Msg_Back{}}
	nav_items[1] = {label = "Forward", shortcut = {.Right_Bracket, mods}, msg = Shell_Msg_Forward{}}
	nav_items[2] = {separator = true}
	nav_items[3] = {label = "Counter & Overview", msg = Shell_Msg_Navigate{path = "/counter"}}

	entries := make([]sk.Menu_Entry(Shell_Msg), 3, context.temp_allocator)
	entries[0] = {label = "File", items = file_items}
	entries[1] = {label = "View", items = view_items}
	entries[2] = {label = "Navigate", items = nav_items}

	return sk.menu_bar(ctx, entries, id = sk.Widget_ID(0xF7000001))
}

@(private = "file")
build_topbar :: proc(ctrl: ^Showcase_Controller, ctx: ^sk.Ctx(Shell_Msg), total_w: f32) -> sk.View {
	th := ctx.theme
	mono := fyre.font_registry_monospace(&ctrl.engine.fonts, ctx.renderer)

	back_btn := sk.button(ctx, "←", Shell_Msg_Back{},
		id = sk.Widget_ID(0xF7000010),
		bg = th.color.elevated, fg = th.color.fg, radius = th.radius.sm, padding = {10, 5})
	fwd_btn := sk.button(ctx, "→", Shell_Msg_Forward{},
		id = sk.Widget_ID(0xF7000011),
		bg = th.color.elevated, fg = th.color.fg, radius = th.radius.sm, padding = {10, 5})
	rel_btn := sk.button(ctx, "↻", Shell_Msg_Reload{},
		id = sk.Widget_ID(0xF7000012),
		bg = th.color.elevated, fg = th.color.fg, radius = th.radius.sm, padding = {10, 5})

	route_pill := sk.row(
		sk.text(ctrl.current_route, th.color.fg, th.font.size_sm, font = mono),
		padding = 6, bg = th.color.elevated, radius = th.radius.sm,
	)
	mime_pill := sk.row(
		sk.text(fyre.CONTENT_TYPE, th.color.fg_muted, th.font.size_xs, font = mono),
		padding = 6, bg = th.color.bg, radius = th.radius.sm,
	)

	theme_label := "Light" if ctrl.engine.is_dark else "Dark"
	theme_btn := sk.button(ctx, theme_label, Shell_Msg_Toggle_Theme{},
		id = sk.Widget_ID(0xF7000013),
		bg = th.color.elevated, fg = th.color.fg, radius = th.radius.sm, padding = {12, 5})

	src_bg := th.color.primary if ctrl.show_inspector else th.color.elevated
	src_fg := th.color.on_primary if ctrl.show_inspector else th.color.fg
	src_btn := sk.button(ctx, "</> Source", Shell_Msg_Toggle_Inspector{},
		id = sk.Widget_ID(0xF7000014),
		bg = src_bg, fg = src_fg, radius = th.radius.sm, padding = {12, 5})

	return sk.row(
		back_btn, fwd_btn, rel_btn,
		route_pill, mime_pill,
		sk.flex(1, sk.spacer(0)),
		theme_btn, src_btn,
		spacing = 8,
		padding = 8,
		width = total_w,
		bg = th.color.surface,
		cross_align = .Center,
	)
}

@(private = "file")
build_sidebar :: proc(ctrl: ^Showcase_Controller, ctx: ^sk.Ctx(Shell_Msg), body_h: f32) -> sk.View {
	th := ctx.theme
	bold_font := sk.font_bold(ctx.renderer) if ctx.renderer != nil else 0
	SIDEBAR_W :: f32(236)

	dummy := new(u8, context.temp_allocator)
	mark := sk.canvas(ctx, dummy, draw_brand_mark, id = sk.Widget_ID(0xF7000020), width = 26, height = 26, min_w = 26, min_h = 26)
	badge := sk.row(
		sk.text("SKALD", th.color.on_primary, 10, font = bold_font),
		padding = 4, bg = th.color.primary, radius = th.radius.sm,
	)
	brand_row := sk.row(
		mark,
		sk.text("Fyre", th.color.fg, 17, font = bold_font),
		badge,
		spacing = 8, cross_align = .Center,
	)
	header := sk.col(
		brand_row,
		sk.text("client-spec v1.2.0 · Vulkan", th.color.fg_muted, th.font.size_xs),
		spacing = 4, padding = 12,
	)

	active_path := route_sidebar_path(ctrl.current_route)
	items := make([dynamic]sk.View, 0, 24, context.temp_allocator)
	last_group := ""
	for r, idx in SHOWCASE_ROUTES {
		if r.group != last_group {
			if len(last_group) > 0 {
				append(&items, sk.spacer(6))
			}
			append(&items, sk.row(
				sk.text(r.group, th.color.fg_muted, 10, font = bold_font),
				padding = 4,
			))
			last_group = r.group
		}
		is_active := r.path == active_path
		lbl := fmt.tprintf("%s  %s", r.index_label, r.title)
		btn_bg := th.color.elevated if is_active else th.color.surface
		btn_fg := th.color.fg if is_active else th.color.fg_muted
		wid := sk.Widget_ID(0xF7000100 + u64(idx))
		btn := sk.button(ctx, lbl, Shell_Msg_Navigate{path = r.path},
			id = wid, bg = btn_bg, fg = btn_fg, radius = th.radius.sm, padding = {10, 6}, font_size = 13, text_align = .Start)
		if is_active {
			accent_bar := sk.col(width = 3, height = 22, bg = th.color.primary, radius = 2)
			append(&items, sk.row(accent_bar, sk.flex(1, btn), spacing = 6, cross_align = .Center))
		} else {
			append(&items, sk.row(sk.spacer(9), sk.flex(1, btn), cross_align = .Center))
		}
	}

	scroll_h := max(body_h - 72, 200)
	nav_list := sk.scroll(ctx,
		{SIDEBAR_W, scroll_h},
		sk.col(..items[:], spacing = 2, padding = 6, width = SIDEBAR_W - 14, cross_align = .Stretch),
		id = sk.Widget_ID(0xF7000021),
	)

	return sk.col(
		header,
		sk.divider(ctx, color = th.color.border),
		nav_list,
		width = SIDEBAR_W, height = body_h,
		bg = th.color.surface,
		cross_align = .Stretch,
	)
}

@(private = "file")
syntax_color :: proc(kind: Syntax_Token_Kind, is_dark: bool, th: ^sk.Theme) -> sk.Color {
	if is_dark {
		switch kind {
		case .Plain:           return th.color.fg
		case .Tag_Or_At:       return sk.rgb(0xfb923c) // warm flame orange
		case .Attr_Or_Prop:    return sk.rgb(0x7dd3fc) // sky blue
		case .String_Val:      return sk.rgb(0x86efac) // emerald
		case .Comment:         return sk.rgb(0x8b95a3) // muted slate
		case .Number_Or_Color: return sk.rgb(0xfde047) // amber gold
		case .Punctuation:     return sk.rgb(0x94a3b8)
		}
	} else {
		switch kind {
		case .Plain:           return th.color.fg
		case .Tag_Or_At:       return sk.rgb(0x9a3412) // deep flame (WCAG AA)
		case .Attr_Or_Prop:    return sk.rgb(0x0369a1) // deep blue (WCAG AA)
		case .String_Val:      return sk.rgb(0x15803d) // forest green (WCAG AA)
		case .Comment:         return sk.rgb(0x57606a)
		case .Number_Or_Color: return sk.rgb(0x92400e) // deep amber (WCAG AA)
		case .Punctuation:     return sk.rgb(0x475569)
		}
	}
	return th.color.fg
}

@(private = "file")
build_source_inspector :: proc(ctrl: ^Showcase_Controller, ctx: ^sk.Ctx(Shell_Msg), insp_w, body_h: f32) -> sk.View {
	th := ctx.theme
	mono := fyre.font_registry_monospace(&ctrl.engine.fonts, ctx.renderer)

	tab_btn :: proc(ctx: ^sk.Ctx(Shell_Msg), label: string, tab: Source_Tab, active: Source_Tab, wid: sk.Widget_ID) -> sk.View {
		th := ctx.theme
		is_act := tab == active
		return sk.button(ctx, label, Shell_Msg_Select_Source_Tab{tab = tab},
			id = wid,
			bg = th.color.primary if is_act else th.color.elevated,
			fg = th.color.on_primary if is_act else th.color.fg,
			radius = th.radius.sm, padding = {8, 4})
	}

	tabs_row := sk.row(
		tab_btn(ctx, "VML", .VML, ctrl.source_tab, sk.Widget_ID(0xF7000201)),
		tab_btn(ctx, "skald.vss", .Skald_VSS, ctrl.source_tab, sk.Widget_ID(0xF7000202)),
		tab_btn(ctx, "tokens.vss", .Tokens_VSS, ctrl.source_tab, sk.Widget_ID(0xF7000203)),
		sk.flex(1, sk.spacer(0)),
		sk.button(ctx, "Copy", Shell_Msg_Copy_Source{},
			id = sk.Widget_ID(0xF7000204),
			bg = th.color.elevated, fg = th.color.fg, radius = th.radius.sm, padding = {10, 4}),
		spacing = 6, padding = 8, width = insp_w, bg = th.color.surface, cross_align = .Center,
	)

	src := showcase_active_source_text(ctrl)
	is_vml := ctrl.source_tab == .VML
	raw_lines := strings.split_lines(src, context.temp_allocator)
	max_lines := min(len(raw_lines), 160)
	line_views := make([dynamic]sk.View, 0, max_lines, context.temp_allocator)
	for i in 0 ..< max_lines {
		ln := raw_lines[i]
		ln_no := fmt.tprintf("%3d ", i + 1)
		toks := tokenize_source_line(ln, is_vml, context.temp_allocator)
		spans := make([dynamic]sk.View, 0, len(toks) + 1, context.temp_allocator)
		append(&spans, sk.text(ln_no, th.color.fg_muted, 11.5, font = mono))
		if len(toks) == 0 {
			append(&spans, sk.text(" ", th.color.fg, 11.5, font = mono))
		} else {
			for tk in toks {
				append(&spans, sk.text(tk.text, syntax_color(tk.kind, ctrl.engine.is_dark, th), 11.5, font = mono))
			}
		}
		append(&line_views, sk.row(..spans[:], spacing = 0))
	}

	scroll_h := max(body_h - 76, 200)
	code_scroll := sk.scroll(ctx,
		{insp_w, scroll_h},
		sk.col(..line_views[:], spacing = 2, padding = 10, cross_align = .Start),
		id = sk.Widget_ID(0xF7000205), horizontal = true,
	)

	footer_txt := ctrl.copied_notice if len(ctrl.copied_notice) > 0 else fmt.tprintf("%d lines · %d bytes · monospace", len(raw_lines), len(src))
	footer := sk.row(
		sk.text(footer_txt, th.color.fg_muted, th.font.size_xs, font = mono),
		padding = 8, width = insp_w, bg = th.color.surface,
	)

	return sk.col(
		tabs_row,
		sk.divider(ctx, color = th.color.border),
		code_scroll,
		sk.divider(ctx, color = th.color.border),
		footer,
		width = insp_w, height = body_h,
		bg = th.color.bg,
		cross_align = .Stretch,
	)
}

shell_build_view :: proc(state: Shell_State, ctx: ^sk.Ctx(Shell_Msg)) -> sk.View {
	ctrl := state.ctrl
	if ctrl == nil { return sk.spacer(0) }

	// Apply live Light / Dark theme directly into Skald's frame theme!
	ctx.theme^ = fyre_theme(ctrl.engine.is_dark)
	th := ctx.theme

	total_w := max(f32(ctrl.engine.viewport_w), 900)
	total_h := max(f32(ctrl.engine.viewport_h), 600)
	TOP_CHROME_H :: f32(82)
	body_h := max(total_h - TOP_CHROME_H, 300)
	SIDEBAR_W :: f32(236)
	INSP_W :: f32(390)

	center_w := total_w - SIDEBAR_W - 2
	if ctrl.show_inspector {
		center_w = max(center_w - INSP_W - 2, 320)
	}

	menu := build_menu_bar(ctrl, ctx)
	topbar := build_topbar(ctrl, ctx, total_w)
	sidebar := build_sidebar(ctrl, ctx, body_h)

	doc_sub := Doc_Render_Sub{engine = &ctrl.engine, avail_w = max(center_w - 24, 300), avail_h = body_h}
	doc_view := sk.map_msg(ctx, doc_sub, render_doc_subview, wrap_fyre_msg)
	center := sk.scroll(ctx,
		{center_w, body_h},
		sk.col(doc_view, width = max(center_w - 14, 300), cross_align = .Stretch),
		id = sk.Widget_ID(0xF7000030),
	)

	body: sk.View
	if ctrl.show_inspector {
		insp := build_source_inspector(ctrl, ctx, INSP_W, body_h)
		body = sk.row(
			sidebar,
			sk.divider(ctx, vertical = true, color = th.color.border),
			center,
			sk.divider(ctx, vertical = true, color = th.color.border),
			insp,
			width = total_w, height = body_h,
			cross_align = .Stretch,
		)
	} else {
		body = sk.row(
			sidebar,
			sk.divider(ctx, vertical = true, color = th.color.border),
			center,
			width = total_w, height = body_h,
			cross_align = .Stretch,
		)
	}

	return sk.col(
		menu,
		sk.divider(ctx, color = th.color.border),
		topbar,
		sk.divider(ctx, color = th.color.border),
		body,
		width = total_w, height = total_h,
		bg = th.color.bg,
		cross_align = .Stretch,
	)
}

// Launch the full interactive Vulkan + SDL3 desktop showcase window.
showcase_run_gui :: proc(cfg: Shell_Config) -> bool {
	ctrl: Showcase_Controller
	if !showcase_controller_init(&ctrl, cfg.initial_route, cfg.dark_theme, cfg.open_inspector, true) {
		fmt.eprintln("[showcase] Failed to initialize Showcase_Controller")
		return false
	}
	defer showcase_controller_destroy(&ctrl)

	g_shell_ctrl = &ctrl
	g_sdl_window = nil
	defer { g_shell_ctrl = nil; g_sdl_window = nil }

	info := route_info_for_path(ctrl.current_route)
	title := fmt.tprintf("Fyre Skald Showcase — %s (%s)", info.title, info.path)

	sk.run(sk.App(Shell_State, Shell_Msg){
		title                  = title,
		size                   = {1280, 800},
		theme                  = fyre_theme(cfg.dark_theme),
		init                   = shell_init,
		update                 = shell_update,
		view                   = shell_build_view,
		on_window_open         = shell_on_window_open,
		on_window_state_change = shell_on_window_resize,
		on_close_request       = shell_on_close_request,
	})
	return true
}

// Offscreen GPU snapshot capture (`--snap <path.png>`) via hidden Vulkan window + `sk.render_view_snapshot_rgba`.
showcase_capture_snapshot :: proc(cfg: Shell_Config, out_png_path: string, logical_w := 1280, logical_h := 800, scale := f32(2.0)) -> bool {
	ctrl: Showcase_Controller
	if !showcase_controller_init(&ctrl, cfg.initial_route, cfg.dark_theme, cfg.open_inspector, false) {
		fmt.eprintln("[snap] Failed to initialize Showcase_Controller")
		return false
	}
	defer showcase_controller_destroy(&ctrl)

	fyre.engine_set_viewport(&ctrl.engine, f64(logical_w), f64(logical_h), f64(scale))

	w, wok := sk.window_open("Fyre Skald Snapshot", {i32(logical_w), i32(logical_h)}, {}, {.HIDDEN})
	if !wok {
		fmt.eprintln("[snap] Failed to open hidden SDL3/Vulkan window")
		return false
	}
	defer sk.window_close(&w)

	r: sk.Renderer
	r.lazy_present = true
	if !sk.renderer_init(&r, &w) {
		fmt.eprintln("[snap] Failed to initialize Skald Vulkan renderer")
		return false
	}
	defer sk.renderer_destroy(&r)

	th := fyre_theme(cfg.dark_theme)
	lbls := sk.labels_en()
	msgs: [dynamic]Shell_Msg
	defer delete(msgs)
	state := Shell_State{ctrl = &ctrl}

	// Keep synthetic cursor off-window during offscreen snapshot so menu_bar doesn't show false hover at (0,0)
	w.input.mouse_pos = {-100, -100}

	// Render 2 warm-up frames so widget rects, font atlas, and raster images settle cleanly.
	rgba: []u8
	pw, ph: int
	ok_snap := false
	for frame_idx in 0 ..< 2 {
		clear(&msgs)
		sk.widget_store_frame_reset(r.targets[0].widgets)
		ctx := sk.Ctx(Shell_Msg){
			theme      = &th,
			labels     = &lbls,
			input      = &w.input,
			msgs       = &msgs,
			widgets    = r.targets[0].widgets,
			renderer   = &r,
			window     = sk.Window_Id(r.targets[0]),
			breakpoint = sk.breakpoint_for_width(f32(logical_w)),
		}
		v := shell_build_view(state, &ctx)
		if frame_idx == 0 {
			tmp_rgba, _, _, tmp_ok := sk.render_view_snapshot_rgba(&r, v, logical_w, logical_h, th.color.bg, scale)
			if tmp_ok { delete(tmp_rgba) }
		} else {
			rgba, pw, ph, ok_snap = sk.render_view_snapshot_rgba(&r, v, logical_w, logical_h, th.color.bg, scale)
		}
		free_all(context.temp_allocator)
	}
	if !ok_snap || len(rgba) == 0 {
		fmt.eprintln("[snap] Failed to render offscreen Vulkan snapshot")
		return false
	}
	defer delete(rgba)

	cpath := strings.clone_to_cstring(out_png_path, context.temp_allocator)
	written := stbi.write_png(cpath, c.int(pw), c.int(ph), 4, raw_data(rgba), c.ptrdiff_t(pw * 4))
	if written == 0 {
		fmt.eprintf("[snap] stbi.write_png failed for %s\n", out_png_path)
		return false
	}
	fmt.printf("[snap] Wrote %dx%d RGBA8 PNG -> %s (route=%s, theme=%s, inspector=%v)\n",
		pw, ph, out_png_path, ctrl.current_route, "dark" if cfg.dark_theme else "light", cfg.open_inspector)
	return true
}
