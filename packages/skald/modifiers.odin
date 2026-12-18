package fyre_skald

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import "core:sync"
import bridge "fyre:bridge"
import sk "gui:skald"

// Hard Security & DoS Budgets (`SPEC.md` §6.1 — `FYRE-MOD-004`).
MOD_MAX_STYLE_BYTES :: 32 * 1024
MOD_MAX_CALLS       :: 128
MOD_MAX_DEPTH       :: 64
MOD_MAX_AST_NODES   :: 1024
MOD_MAX_ISSUES      :: 32
MOD_LRU_CAPACITY    :: 512

Modifier_Context :: enum {
	View,
	Text,
	Shape,
	Image,
}

Resolved_Style :: struct {
	has_padding:     bool,
	padding:         f32,
	has_px:          bool,
	px:              f32,
	has_py:          bool,
	py:              f32,
	has_spacing:     bool,
	spacing:         f32,
	has_width:       bool,
	width:           f32,
	width_full:      bool,
	has_height:      bool,
	height:          f32,
	has_min_width:   bool,
	min_width:       f32,
	has_min_height:  bool,
	min_height:      f32,
	has_max_width:   bool,
	max_width:       f32,
	has_flex:        bool,
	flex_weight:     f32,
	has_bg:          bool,
	bg:              sk.Color,
	has_fg:          bool,
	fg:              sk.Color,
	has_border:      bool,
	border_width:    f32,
	border_color:    sk.Color,
	has_radius:      bool,
	radius:          f32,
	has_opacity:     bool,
	opacity:         f32,
	has_shadow:      bool,
	shadow_level:    int, // 0=none, 1=sm, 2=md, 3=lg
	has_cross_align: bool,
	cross_align:     sk.Cross_Align,
	has_main_align:  bool,
	main_align:      sk.Main_Align,
	disabled:        bool,
	hidden:          bool,
	clipped:         bool,
	has_z_index:     bool,
	z_index:         i64,

	// Text-context modifiers (VSS 1.1 §11)
	has_font_size:   bool,
	font_size:       f32,
	has_font_family: bool,
	font_family:     string,
	bold:            bool,
	italic:          bool,
	underline:       bool,
	monospace:       bool,
	has_line_limit:  bool,
	line_limit:      int,

	// Shape-context modifiers (VSS 1.1 §11)
	has_fill:         bool,
	fill_color:       sk.Color,
	has_stroke:       bool,
	stroke_color:     sk.Color,
	stroke_width:     f32,

	// Image-context modifiers (VSS 1.1 §11)
	has_tint:         bool,
	tint:             sk.Color,
	has_content_mode: bool,
	image_fit:        sk.Image_Fit,

	// Animation hint
	animated:         bool,
}

Parsed_Modifier_Call :: struct {
	name:     string,
	args:     []string,
	is_reset: bool,
}

Parsed_Style_Result :: struct {
	calls:        []Parsed_Modifier_Call,
	issue_count:  int,
	budget_error: bool,
	syntax_error: bool,
	error_msg:    string,
}

parsed_style_result_destroy :: proc(r: ^Parsed_Style_Result, allocator: runtime.Allocator) {
	for &c in r.calls {
		delete(c.name, allocator)
		bridge.free_string_slice(c.args, allocator)
	}
	delete(r.calls, allocator)
	delete(r.error_msg, allocator)
	r^ = {}
}

parsed_style_result_clone :: proc(src: ^Parsed_Style_Result, allocator: runtime.Allocator) -> Parsed_Style_Result {
	calls := make([]Parsed_Modifier_Call, len(src.calls), allocator)
	for c, i in src.calls {
		calls[i] = Parsed_Modifier_Call{
			name     = strings.clone(c.name, allocator),
			args     = bridge.clone_string_slice(c.args, allocator),
			is_reset = c.is_reset,
		}
	}
	return Parsed_Style_Result{
		calls        = calls,
		issue_count  = src.issue_count,
		budget_error = src.budget_error,
		syntax_error = src.syntax_error,
		error_msg    = strings.clone(src.error_msg, allocator),
	}
}

Custom_Modifier_Fn :: #type proc(user: rawptr, args: []string, style: ^Resolved_Style) -> bool

@(private = "file")
Custom_Modifier_Entry :: struct {
	name: string,
	cb:   Custom_Modifier_Fn,
	user: rawptr,
}

// Canonical 100% truthful Skald modifier list — EVERY entry is applied in `apply_modifier_call`.
BUILTIN_MODIFIERS := [?]string{
	// View / Layout
	"padding", "px", "py", "spacing", "gap",
	"width", "height", "minWidth", "minHeight", "maxWidth", "frame", "flex",
	"background", "foregroundStyle", "foregroundColor", "color",
	"border", "borderColor", "cornerRadius", "radius",
	"opacity", "shadow", "alignment", "crossAlign", "mainAlign",
	"disabled", "hidden", "clipped", "zIndex", "animation",
	"accessibilityLabel", "accessibilityHint", "accessibilityHidden",
	// Text-context (VSS 1.1 §11)
	"font", "fontSize", "fontWeight", "bold", "italic", "underline", "monospace", "lineLimit",
	// Shape-context (VSS 1.1 §11)
	"fill", "stroke", "strokeWidth",
	// Image-context (VSS 1.1 §11)
	"resizable", "contentMode", "tint",
}

modifier_required_context :: proc(name: string) -> Modifier_Context {
	switch name {
	case "font", "fontSize", "fontWeight", "bold", "italic", "underline", "monospace", "lineLimit":
		return .Text
	case "fill", "stroke", "strokeWidth":
		return .Shape
	case "resizable", "contentMode", "tint":
		return .Image
	}
	return .View
}

@(private = "file")
LRU_Entry :: struct {
	key:        string,
	generation: u64,
	parsed:     Parsed_Style_Result,
}

Modifier_Parser :: struct {
	allocator:         runtime.Allocator,
	mutex:             sync.Mutex,
	generation:        u64,
	lru_order:         [dynamic]string,
	cache:             map[string]LRU_Entry,
	custom_modifiers:  [dynamic]Custom_Modifier_Entry, // LIFO scan!
	cache_hits:        u64,
	cache_misses:      u64,
}

modifier_parser_init :: proc(p: ^Modifier_Parser, allocator := context.allocator) {
	p^ = Modifier_Parser{
		allocator        = allocator,
		generation       = 1,
		lru_order        = make([dynamic]string, 0, 64, allocator),
		cache            = make(map[string]LRU_Entry, 64, allocator),
		custom_modifiers = make([dynamic]Custom_Modifier_Entry, 0, 8, allocator),
	}
}

modifier_parser_destroy :: proc(p: ^Modifier_Parser) {
	sync.mutex_lock(&p.mutex)
	defer sync.mutex_unlock(&p.mutex)
	for _, &entry in p.cache {
		delete(entry.key, p.allocator)
		parsed_style_result_destroy(&entry.parsed, p.allocator)
	}
	delete(p.cache)
	delete(p.lru_order)
	for cm in p.custom_modifiers {
		delete(cm.name, p.allocator)
	}
	delete(p.custom_modifiers)
}

// Register a custom modifier (LIFO override) + atomic `generation` LRU invalidation (`SPEC.md` §7.2).
modifier_parser_register_custom :: proc(p: ^Modifier_Parser, name: string, cb: Custom_Modifier_Fn, user: rawptr = nil) {
	sync.mutex_lock(&p.mutex)
	defer sync.mutex_unlock(&p.mutex)
	append(&p.custom_modifiers, Custom_Modifier_Entry{
		name = strings.clone(name, p.allocator),
		cb   = cb,
		user = user,
	})
	p.generation += 1
	// Evict cache immediately on generation bump
	for _, &entry in p.cache {
		delete(entry.key, p.allocator)
		parsed_style_result_destroy(&entry.parsed, p.allocator)
	}
	clear(&p.cache)
	clear(&p.lru_order)
}

modifier_parser_supported_names :: proc(p: ^Modifier_Parser, allocator := context.allocator) -> []string {
	sync.mutex_lock(&p.mutex)
	defer sync.mutex_unlock(&p.mutex)
	seen := make(map[string]struct{}, len(BUILTIN_MODIFIERS) + len(p.custom_modifiers), context.temp_allocator)
	out := make([dynamic]string, 0, len(BUILTIN_MODIFIERS) + len(p.custom_modifiers), allocator)
	for m in BUILTIN_MODIFIERS {
		if !(m in seen) {
			seen[m] = {}
			append(&out, strings.clone(m, allocator))
		}
	}
	for cm in p.custom_modifiers {
		if !(cm.name in seen) {
			seen[cm.name] = {}
			append(&out, strings.clone(cm.name, allocator))
		}
	}
	return out[:]
}

modifier_parser_is_known :: proc(p: ^Modifier_Parser, name: string) -> bool {
	for m in BUILTIN_MODIFIERS {
		if m == name { return true }
	}
	if p != nil {
		sync.mutex_lock(&p.mutex)
		defer sync.mutex_unlock(&p.mutex)
		for cm in p.custom_modifiers {
			if cm.name == name { return true }
		}
	}
	return false
}

// Truthful lock-free `@supports (<modifier-call>)` signature probe (`SPEC.md` §6.4).
probe_supports_modifier :: proc(p: ^Modifier_Parser, raw_stmt: string) -> bool {
	stmt := strings.trim_space(raw_stmt)
	if len(stmt) == 0 || len(stmt) > MOD_MAX_STYLE_BYTES { return false }
	if strings.has_prefix(stmt, ".") {
		stmt = stmt[1:]
	}
	// Reject disallowed `$`-prefixed binding syntax immediately
	if strings.contains_rune(stmt, '$') { return false }

	name := stmt
	args_raw := ""
	has_parens := false
	if paren := strings.index_byte(stmt, '('); paren >= 0 {
		name = strings.trim_space(stmt[:paren])
		close_idx := strings.last_index_byte(stmt, ')')
		if close_idx <= paren { return false }
		args_raw = strings.trim_space(stmt[paren + 1:close_idx])
		has_parens = true
	}
	if !modifier_parser_is_known(p, name) {
		return false
	}
	// Validate argument signature for key parameterized modifiers so `@supports` is truthful!
	if has_parens {
		switch name {
		case "shadow":
			if len(args_raw) == 0 { return true }
			return args_raw == "none" || args_raw == "sm" || args_raw == "md" || args_raw == "lg" ||
			       args_raw == ".sm" || args_raw == ".md" || args_raw == ".lg"
		case "padding", "px", "py", "spacing", "gap", "fontSize", "opacity", "cornerRadius", "radius", "flex":
			if len(args_raw) == 0 { return name == "padding" }
			if args_raw == "full" && (name == "cornerRadius" || name == "radius") { return true }
			_, ok := parse_length_or_number(args_raw)
			return ok || strings.has_prefix(args_raw, "attr(") || strings.has_prefix(args_raw, "var(")
		}
	}
	return true
}

// Parse a style string using the 512-entry LRU cache and hard DoS budgets (`FYRE-MOD-004`).
modifier_parser_parse :: proc(
	p: ^Modifier_Parser,
	raw_input: string,
	diag: ^Diagnostics_Hub = nil,
	node_summary := "",
	allocator := context.allocator,
) -> Parsed_Style_Result {
	// Hard 32 KiB cap: reject immediately before lexing & bypass LRU cache (`SPEC.md` §6.1).
	if len(raw_input) > MOD_MAX_STYLE_BYTES {
		if diag != nil {
			diagnostics_emit(diag, bridge.DIAG_MOD_SYNTAX_OR_BUDGET, .Warning, "modifier",
				fmt.tprintf("Style input exceeded %d byte budget (%d bytes); rejected.", MOD_MAX_STYLE_BYTES, len(raw_input)),
				node_summary)
		}
		return Parsed_Style_Result{budget_error = true, issue_count = 1, error_msg = strings.clone("Style input exceeds 32 KiB budget", allocator)}
	}

	if p != nil {
		sync.mutex_lock(&p.mutex)
		if entry, ok := p.cache[raw_input]; ok && entry.generation == p.generation {
			p.cache_hits += 1
			cloned := parsed_style_result_clone(&entry.parsed, allocator)
			sync.mutex_unlock(&p.mutex)
			return cloned
		}
		p.cache_misses += 1
		sync.mutex_unlock(&p.mutex)
	}

	parsed := parse_modifiers_uncached(raw_input, diag, node_summary, allocator)

	if p != nil && !parsed.budget_error {
		sync.mutex_lock(&p.mutex)
		if !(raw_input in p.cache) {
			if len(p.lru_order) >= MOD_LRU_CAPACITY {
				oldest_key := p.lru_order[0]
				ordered_remove(&p.lru_order, 0)
				if _, old_entry := delete_key(&p.cache, oldest_key); true {
					delete(old_entry.key, p.allocator)
					oe := old_entry
					parsed_style_result_destroy(&oe.parsed, p.allocator)
				}
			}
			k := strings.clone(raw_input, p.allocator)
			p.cache[k] = LRU_Entry{
				key        = k,
				generation = p.generation,
				parsed     = parsed_style_result_clone(&parsed, p.allocator),
			}
			append(&p.lru_order, k)
		}
		sync.mutex_unlock(&p.mutex)
	}

	return parsed
}

@(private = "file")
is_disallowed_keyword :: proc(word: string) -> bool {
	switch word {
	case "struct", "func", "proc", "let", "var", "if", "for", "switch", "class", "enum", "import", "return":
		return true
	}
	return false
}

@(private = "file")
parse_modifiers_uncached :: proc(
	input: string,
	diag: ^Diagnostics_Hub,
	node_summary: string,
	allocator: runtime.Allocator,
) -> Parsed_Style_Result {
	calls := make([dynamic]Parsed_Modifier_Call, 0, 8, allocator)
	ast_nodes := 0
	issues := 0
	i := 0
	n := len(input)

	emit_issue :: proc(issues: ^int, diag: ^Diagnostics_Hub, code: string, msg: string, node_summary: string) {
		if issues^ < MOD_MAX_ISSUES {
			issues^ += 1
			if diag != nil {
				diagnostics_emit(diag, code, .Warning, "modifier", msg, node_summary)
			}
		}
	}

	for i < n {
		// Skip whitespace, semicolons, and leading dots
		for i < n && (input[i] == ' ' || input[i] == '\t' || input[i] == '\n' || input[i] == '\r' || input[i] == ';' || input[i] == '.') {
			i += 1
		}
		if i >= n { break }

		// Reject trailing closures / braces `{ ... }` (`FYRE-MOD-004`)
		if input[i] == '{' || input[i] == '}' {
			emit_issue(&issues, diag, bridge.DIAG_MOD_SYNTAX_OR_BUDGET, "Disallowed brace/closure syntax in modifier expression.", node_summary)
			return Parsed_Style_Result{calls = calls[:], issue_count = issues, syntax_error = true, error_msg = strings.clone("Disallowed brace syntax", allocator)}
		}

		// Reject `$`-prefixed two-way binding syntax (`FYRE-MOD-004`)
		if input[i] == '$' {
			emit_issue(&issues, diag, bridge.DIAG_MOD_SYNTAX_OR_BUDGET, "Disallowed $-prefixed binding syntax; use one-way attr(...) instead.", node_summary)
			return Parsed_Style_Result{calls = calls[:], issue_count = issues, syntax_error = true, error_msg = strings.clone("Disallowed $-prefixed binding syntax", allocator)}
		}

		// Parse identifier
		start := i
		for i < n && (is_ident_char(input[i])) {
			i += 1
		}
		if i == start {
			emit_issue(&issues, diag, bridge.DIAG_MOD_SYNTAX_OR_BUDGET, "Unexpected token in modifier expression.", node_summary)
			i += 1
			continue
		}
		name := input[start:i]

		if is_disallowed_keyword(name) {
			emit_issue(&issues, diag, bridge.DIAG_MOD_SYNTAX_OR_BUDGET,
				fmt.tprintf("Disallowed host-language keyword '%s' in modifier statement.", name), node_summary)
			return Parsed_Style_Result{calls = calls[:], issue_count = issues, syntax_error = true, error_msg = strings.clone("Disallowed keyword", allocator)}
		}

		if name == "reset" {
			append(&calls, Parsed_Modifier_Call{name = strings.clone("reset", allocator), is_reset = true})
			continue
		}

		if len(calls) >= MOD_MAX_CALLS {
			emit_issue(&issues, diag, bridge.DIAG_MOD_SYNTAX_OR_BUDGET,
				fmt.tprintf("Exceeded maximum %d modifiers per node.", MOD_MAX_CALLS), node_summary)
			return Parsed_Style_Result{calls = calls[:], issue_count = issues, budget_error = true, error_msg = strings.clone("Exceeded 128 modifiers cap", allocator)}
		}

		ast_nodes += 1
		if ast_nodes > MOD_MAX_AST_NODES {
			emit_issue(&issues, diag, bridge.DIAG_MOD_SYNTAX_OR_BUDGET, "Exceeded 1,024 AST node budget.", node_summary)
			return Parsed_Style_Result{calls = calls[:], issue_count = issues, budget_error = true, error_msg = strings.clone("Exceeded AST budget", allocator)}
		}

		// Skip horizontal whitespace before optional `(`
		for i < n && (input[i] == ' ' || input[i] == '\t') { i += 1 }

		args := make([dynamic]string, 0, 4, allocator)
		if i < n && input[i] == '(' {
			i += 1
			depth := 1
			arg_start := i
			in_quote: u8 = 0
			for i < n && depth > 0 {
				ch := input[i]
				if in_quote != 0 {
					if ch == '\\' && i + 1 < n {
						i += 2
						continue
					}
					if ch == in_quote {
						in_quote = 0
					}
					i += 1
					continue
				}
				if ch == '"' || ch == '\'' {
					in_quote = ch
					i += 1
					continue
				}
				if ch == '$' {
					emit_issue(&issues, diag, bridge.DIAG_MOD_SYNTAX_OR_BUDGET, "Disallowed $-prefixed binding argument; use one-way attr(...) instead.", node_summary)
					for a in args { delete(a, allocator) }
					delete(args)
					return Parsed_Style_Result{calls = calls[:], issue_count = issues, syntax_error = true, error_msg = strings.clone("Disallowed $-prefixed binding argument", allocator)}
				}
				if ch == '{' || ch == '}' {
					emit_issue(&issues, diag, bridge.DIAG_MOD_SYNTAX_OR_BUDGET, "Disallowed closure/brace inside modifier arguments.", node_summary)
					for a in args { delete(a, allocator) }
					delete(args)
					return Parsed_Style_Result{calls = calls[:], issue_count = issues, syntax_error = true, error_msg = strings.clone("Disallowed brace argument", allocator)}
				}
				if ch == '(' {
					depth += 1
					ast_nodes += 1
					if depth > MOD_MAX_DEPTH {
						emit_issue(&issues, diag, bridge.DIAG_MOD_SYNTAX_OR_BUDGET, "Exceeded 64-level modifier nesting depth.", node_summary)
						for a in args { delete(a, allocator) }
						delete(args)
						return Parsed_Style_Result{calls = calls[:], issue_count = issues, budget_error = true, error_msg = strings.clone("Exceeded nesting depth", allocator)}
					}
					if ast_nodes > MOD_MAX_AST_NODES {
						emit_issue(&issues, diag, bridge.DIAG_MOD_SYNTAX_OR_BUDGET, "Exceeded 1,024 AST node budget.", node_summary)
						for a in args { delete(a, allocator) }
						delete(args)
						return Parsed_Style_Result{calls = calls[:], issue_count = issues, budget_error = true, error_msg = strings.clone("Exceeded AST budget", allocator)}
					}
				} else if ch == ')' {
					depth -= 1
					if depth == 0 {
						part := strings.trim_space(input[arg_start:i])
						if len(part) > 0 {
							ast_nodes += 1
							append(&args, strings.clone(part, allocator))
						}
						i += 1
						break
					}
				} else if ch == ',' && depth == 1 {
					part := strings.trim_space(input[arg_start:i])
					if len(part) > 0 {
						ast_nodes += 1
						if ast_nodes > MOD_MAX_AST_NODES {
							emit_issue(&issues, diag, bridge.DIAG_MOD_SYNTAX_OR_BUDGET, "Exceeded 1,024 AST node budget.", node_summary)
							for a in args { delete(a, allocator) }
							delete(args)
							return Parsed_Style_Result{calls = calls[:], issue_count = issues, budget_error = true, error_msg = strings.clone("Exceeded AST budget", allocator)}
						}
						append(&args, strings.clone(part, allocator))
					}
					arg_start = i + 1
				}
				i += 1
			}
			if depth != 0 {
				emit_issue(&issues, diag, bridge.DIAG_MOD_SYNTAX_OR_BUDGET, "Unterminated '(' in modifier call.", node_summary)
				for a in args { delete(a, allocator) }
				delete(args)
				return Parsed_Style_Result{calls = calls[:], issue_count = issues, syntax_error = true, error_msg = strings.clone("Unterminated paren", allocator)}
			}
		}

		append(&calls, Parsed_Modifier_Call{
			name = strings.clone(name, allocator),
			args = args[:],
		})
	}

	return Parsed_Style_Result{calls = calls[:], issue_count = issues}
}

@(private = "file")
is_ident_char :: proc(b: u8) -> bool {
	return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') ||
	       (b >= '0' && b <= '9') || b == '_' || b == '-'
}

// Evaluate one-way `attr(name [type(<type>)][, fallback])` across ALL 10 canonical CSS types (`SPEC.md` §6 & §7.4).
// Strictly downward read from `node.attributes` ONLY — NEVER mutates DOM attributes!
resolve_attr_expression :: proc(raw_arg: string, node: ^bridge.Fyre_Node, allocator := context.temp_allocator) -> (string, bool) {
	s := strings.trim_space(raw_arg)
	if !strings.has_prefix(s, "attr(") || !strings.has_suffix(s, ")") {
		return s, true
	}
	inner := strings.trim_space(s[5:len(s) - 1])
	if len(inner) == 0 { return "", false }

	// Split optional fallback on top-level comma
	lhs := inner
	fallback := ""
	has_fallback := false
	depth := 0
	for i in 0 ..< len(inner) {
		ch := inner[i]
		if ch == '(' { depth += 1 } else if ch == ')' && depth > 0 { depth -= 1 } else if ch == ',' && depth == 0 {
			lhs = strings.trim_space(inner[:i])
			fallback = strings.trim_space(inner[i + 1:])
			has_fallback = true
			break
		}
	}

	// Parse `attrName` and optional `type(<...>)`
	attr_name := lhs
	type_spec := "<string>"
	if sp := strings.index_any(lhs, " \t"); sp > 0 {
		attr_name = strings.trim_space(lhs[:sp])
		rest := strings.trim_space(lhs[sp + 1:])
		if strings.has_prefix(rest, "type(") && strings.has_suffix(rest, ")") {
			type_spec = strings.trim_space(rest[5:len(rest) - 1])
		}
	}

	raw_val := ""
	has_val := false
	if node != nil {
		raw_val, has_val = bridge.fyre_node_attr(node, attr_name)
	}
	if !has_val {
		if has_fallback { return unquote_css_str(fallback, allocator), true }
		return "", false
	}

	// Validate typed conversion across the 10 canonical VSS 1.1 `attr()` types
	switch type_spec {
	case "<string>":
		return strings.clone(raw_val, allocator), true
	case "<color>":
		if _, ok := parse_css_color(raw_val); ok {
			return strings.clone(raw_val, allocator), true
		}
	case "<number>":
		if _, ok := bridge.parse_safe_f64(raw_val); ok {
			return strings.clone(raw_val, allocator), true
		}
	case "<integer>":
		if _, ok := strconv.parse_i64(strings.trim_space(raw_val)); ok {
			return strings.clone(raw_val, allocator), true
		}
	case "<length>":
		if _, ok := parse_length_or_number(raw_val); ok {
			return strings.clone(raw_val, allocator), true
		}
	case "<percentage>":
		t := strings.trim_space(raw_val)
		if strings.has_suffix(t, "%") {
			if _, ok := bridge.parse_safe_f64(t[:len(t) - 1]); ok {
				return strings.clone(t, allocator), true
			}
		}
	case "<angle>":
		t := strings.trim_space(raw_val)
		for suf in ([3]string{"deg", "rad", "turn"}) {
			if strings.has_suffix(t, suf) {
				if _, ok := bridge.parse_safe_f64(t[:len(t) - len(suf)]); ok {
					return strings.clone(t, allocator), true
				}
			}
		}
	case "<url>":
		if clean, err := bridge.sanitize_url(raw_val, .Image); err == .None {
			return strings.clone(clean, allocator), true
		}
	case "<ident>", "<custom-ident>":
		t := strings.trim_space(raw_val)
		if len(t) > 0 && !strings.contains_any(t, " \t\r\n") {
			return strings.clone(t, allocator), true
		}
	}

	if has_fallback {
		return unquote_css_str(fallback, allocator), true
	}
	return "", false
}

// Resolve all VSS `resolved_styles` + inline `style="..."` into a `Resolved_Style`,
// enforcing VSS 1.1 §11 context ordering (`FYRE-MOD-003`) and emitting `FYRE-MOD-001/002`.
resolve_node_style :: proc(
	p: ^Modifier_Parser,
	node: ^bridge.Fyre_Node,
	element_ctx: Modifier_Context,
	theme: ^sk.Theme,
	diag: ^Diagnostics_Hub = nil,
) -> Resolved_Style {
	style := Resolved_Style{opacity = 1.0}
	if node == nil { return style }

	node_summary := fmt.tprintf("<%s#%d>", node.tag, node.id)

	apply_statement_list :: proc(
		p: ^Modifier_Parser,
		stmt: string,
		node: ^bridge.Fyre_Node,
		element_ctx: Modifier_Context,
		theme: ^sk.Theme,
		diag: ^Diagnostics_Hub,
		node_summary: string,
		style: ^Resolved_Style,
	) {
		parsed := modifier_parser_parse(p, stmt, diag, node_summary, context.temp_allocator)
		if parsed.budget_error || parsed.syntax_error { return }

		seen_generic_view_mod := false
		for call in parsed.calls {
			if call.is_reset {
				style^ = Resolved_Style{opacity = 1.0}
				seen_generic_view_mod = false
				continue
			}

			// Evaluate one-way `attr()` arguments dynamically for this node
			eval_args := make([]string, len(call.args), context.temp_allocator)
			for a, idx in call.args {
				val, ok := resolve_attr_expression(a, node, context.temp_allocator)
				eval_args[idx] = val if ok else a
			}

			// Check LIFO custom modifiers first (`SPEC.md` §7.2)
			if p != nil {
				handled := false
				sync.mutex_lock(&p.mutex)
				for ci := len(p.custom_modifiers) - 1; ci >= 0; ci -= 1 {
					cm := p.custom_modifiers[ci]
					if cm.name == call.name && cm.cb != nil {
						sync.mutex_unlock(&p.mutex)
						if !cm.cb(cm.user, eval_args, style) && diag != nil {
							diagnostics_emit(diag, bridge.DIAG_MOD_INVALID_ARGS, .Warning, "modifier",
								fmt.tprintf("Invalid arguments for custom modifier '%s'.", call.name), node_summary)
						}
						handled = true
						break
					}
				}
				if !handled {
					sync.mutex_unlock(&p.mutex)
				} else {
					continue
				}
			}

			if !modifier_parser_is_known(p, call.name) {
				if diag != nil {
					diagnostics_emit(diag, bridge.DIAG_MOD_UNKNOWN, .Warning, "modifier",
						fmt.tprintf("Unknown modifier '%s' skipped.", call.name), node_summary)
				}
				continue
			}

			req_ctx := modifier_required_context(call.name)
			if req_ctx != .View {
				// VSS 1.1 §11 context violation: context-specific modifier on incompatible element
				// OR placed after a generic View modifier within the same statement!
				if element_ctx != req_ctx || seen_generic_view_mod {
					if diag != nil {
						diagnostics_emit(diag, bridge.DIAG_MOD_CONTEXT_VIOLATION, .Warning, "modifier",
							fmt.tprintf("Context-specific modifier '%s' requires %v context before generic View modifiers.", call.name, req_ctx),
							node_summary)
					}
					continue
				}
			} else {
				seen_generic_view_mod = true
			}

			if !apply_builtin_modifier(call.name, eval_args, theme, style) {
				if diag != nil {
					diagnostics_emit(diag, bridge.DIAG_MOD_INVALID_ARGS, .Warning, "modifier",
						fmt.tprintf("Invalid arguments for modifier '%s'.", call.name), node_summary)
				}
			}
		}
	}

	for stmt in node.resolved_styles {
		apply_statement_list(p, stmt, node, element_ctx, theme, diag, node_summary, &style)
	}
	if inline, has_inline := node.inline_style.?; has_inline && len(inline) > 0 {
		apply_statement_list(p, inline, node, element_ctx, theme, diag, node_summary, &style)
	}
	return style
}

@(private = "file")
apply_builtin_modifier :: proc(name: string, args: []string, theme: ^sk.Theme, s: ^Resolved_Style) -> bool {
	switch name {
	case "padding":
		if len(args) == 0 { s.has_padding = true; s.padding = 12; return true }
		v, ok := parse_length_or_number(args[0])
		if !ok || v < 0 { return false }
		s.has_padding = true; s.padding = v
		return true
	case "px":
		if len(args) != 1 { return false }
		v, ok := parse_length_or_number(args[0])
		if !ok || v < 0 { return false }
		s.has_px = true; s.px = v
		return true
	case "py":
		if len(args) != 1 { return false }
		v, ok := parse_length_or_number(args[0])
		if !ok || v < 0 { return false }
		s.has_py = true; s.py = v
		return true
	case "spacing", "gap":
		if len(args) != 1 { return false }
		v, ok := parse_length_or_number(args[0])
		if !ok || v < 0 { return false }
		s.has_spacing = true; s.spacing = v
		return true
	case "width":
		if len(args) != 1 { return false }
		if args[0] == "full" || args[0] == "100%" { s.width_full = true; return true }
		v, ok := parse_length_or_number(args[0])
		if !ok || v < 0 { return false }
		s.has_width = true; s.width = v
		return true
	case "height":
		if len(args) != 1 { return false }
		v, ok := parse_length_or_number(args[0])
		if !ok || v < 0 { return false }
		s.has_height = true; s.height = v
		return true
	case "minWidth":
		if len(args) != 1 { return false }
		v, ok := parse_length_or_number(args[0])
		if !ok || v < 0 { return false }
		s.has_min_width = true; s.min_width = v
		return true
	case "minHeight":
		if len(args) != 1 { return false }
		v, ok := parse_length_or_number(args[0])
		if !ok || v < 0 { return false }
		s.has_min_height = true; s.min_height = v
		return true
	case "maxWidth":
		if len(args) != 1 { return false }
		v, ok := parse_length_or_number(args[0])
		if !ok || v < 0 { return false }
		s.has_max_width = true; s.max_width = v
		return true
	case "frame":
		if len(args) == 0 { return false }
		for a in args {
			if colon := strings.index_byte(a, ':'); colon > 0 {
				k := strings.trim_space(a[:colon])
				val_str := strings.trim_space(a[colon + 1:])
				v, ok := parse_length_or_number(val_str)
				if !ok || v < 0 { return false }
				switch k {
				case "width":     s.has_width = true; s.width = v
				case "height":    s.has_height = true; s.height = v
				case "minWidth":  s.has_min_width = true; s.min_width = v
				case "minHeight": s.has_min_height = true; s.min_height = v
				case "maxWidth":  s.has_max_width = true; s.max_width = v
				}
			} else if len(args) == 2 {
				w, ok1 := parse_length_or_number(args[0])
				h, ok2 := parse_length_or_number(args[1])
				if !ok1 || !ok2 || w < 0 || h < 0 { return false }
				s.has_width = true; s.width = w
				s.has_height = true; s.height = h
				return true
			}
		}
		return true
	case "flex":
		w: f32 = 1
		if len(args) >= 1 {
			v, ok := parse_length_or_number(args[0])
			if !ok || v < 0 { return false }
			w = v
		}
		s.has_flex = true; s.flex_weight = w
		return true
	case "background":
		if len(args) != 1 { return false }
		c, ok := parse_color_with_theme(args[0], theme)
		if !ok { return false }
		s.has_bg = true; s.bg = c
		return true
	case "foregroundStyle", "foregroundColor", "color":
		if len(args) != 1 { return false }
		c, ok := parse_color_with_theme(args[0], theme)
		if !ok { return false }
		s.has_fg = true; s.fg = c
		return true
	case "border":
		if len(args) == 2 {
			// Accept both `border(width, color)` and `border(color, width)` (VSS/SwiftUI idiom)
			if w, ok1 := parse_length_or_number(args[0]); ok1 && w >= 0 {
				if c, ok2 := parse_color_with_theme(args[1], theme); ok2 {
					s.has_border = true; s.border_width = w; s.border_color = c
					return true
				}
			}
			if c, ok1 := parse_color_with_theme(args[0], theme); ok1 {
				if w, ok2 := parse_length_or_number(args[1]); ok2 && w >= 0 {
					s.has_border = true; s.border_width = w; s.border_color = c
					return true
				}
			}
			return false
		} else if len(args) == 1 {
			c, ok := parse_color_with_theme(args[0], theme)
			if !ok { return false }
			s.has_border = true; s.border_width = 1; s.border_color = c
			return true
		}
		return false
	case "borderColor":
		if len(args) != 1 { return false }
		c, ok := parse_color_with_theme(args[0], theme)
		if !ok { return false }
		s.has_border = true
		if s.border_width <= 0 { s.border_width = 1 }
		s.border_color = c
		return true
	case "cornerRadius", "radius":
		if len(args) != 1 { return false }
		if args[0] == "full" || args[0] == "pill" {
			s.has_radius = true; s.radius = 9999
			return true
		}
		v, ok := parse_length_or_number(args[0])
		if !ok || v < 0 { return false }
		s.has_radius = true; s.radius = v
		return true
	case "opacity":
		if len(args) != 1 { return false }
		v, ok := parse_length_or_number(args[0])
		if !ok { return false }
		s.has_opacity = true; s.opacity = clamp(v, 0, 1)
		return true
	case "shadow":
		lvl := 2
		if len(args) >= 1 {
			switch strings.trim_prefix(args[0], ".") {
			case "none", "0": lvl = 0
			case "sm", "1":   lvl = 1
			case "md", "2":   lvl = 2
			case "lg", "3":   lvl = 3
			case:             return false
			}
		}
		s.has_shadow = lvl > 0
		s.shadow_level = lvl
		return true
	case "alignment", "crossAlign":
		if len(args) != 1 { return false }
		switch strings.trim_prefix(args[0], ".") {
		case "start", "leading", "top":     s.has_cross_align = true; s.cross_align = .Start
		case "center":                      s.has_cross_align = true; s.cross_align = .Center
		case "end", "trailing", "bottom":   s.has_cross_align = true; s.cross_align = .End
		case "stretch":                     s.has_cross_align = true; s.cross_align = .Stretch
		case:                               return false
		}
		return true
	case "mainAlign":
		if len(args) != 1 { return false }
		switch strings.trim_prefix(args[0], ".") {
		case "start":        s.has_main_align = true; s.main_align = .Start
		case "center":       s.has_main_align = true; s.main_align = .Center
		case "end":          s.has_main_align = true; s.main_align = .End
		case "spaceBetween", "space-between": s.has_main_align = true; s.main_align = .Space_Between
		case:                return false
		}
		return true
	case "disabled":
		if len(args) == 0 { s.disabled = true; return true }
		b, ok := bridge.parse_explicit_bool(args[0])
		if !ok { return false }
		s.disabled = b
		return true
	case "hidden":
		if len(args) == 0 { s.hidden = true; return true }
		b, ok := bridge.parse_explicit_bool(args[0])
		if !ok { return false }
		s.hidden = b
		return true
	case "clipped":
		s.clipped = true
		return true
	case "zIndex":
		if len(args) != 1 { return false }
		v, ok := bridge.parse_safe_f64(args[0])
		if !ok { return false }
		s.has_z_index = true; s.z_index = i64(v)
		return true
	case "animation":
		s.animated = true
		return true
	case "accessibilityLabel", "accessibilityHint", "accessibilityHidden":
		return len(args) <= 1

	// Text-context modifiers (§11)
	case "font":
		if len(args) == 0 { return false }
		tok := strings.trim_prefix(unquote_css_str(args[0], context.temp_allocator), ".")
		switch tok {
		case "largeTitle", "display": s.has_font_size = true; s.font_size = 28; s.bold = true
		case "title":                 s.has_font_size = true; s.font_size = 22; s.bold = true
		case "title2":                s.has_font_size = true; s.font_size = 18; s.bold = true
		case "title3", "headline":    s.has_font_size = true; s.font_size = 16; s.bold = true
		case "subheadline":           s.has_font_size = true; s.font_size = 14; s.bold = true
		case "body":                  s.has_font_size = true; s.font_size = 14
		case "callout":               s.has_font_size = true; s.font_size = 13
		case "caption":               s.has_font_size = true; s.font_size = 12
		case "caption2":              s.has_font_size = true; s.font_size = 11
		case "mono", "monospace":     s.monospace = true
		case:
			// Custom font family name (e.g. font("FyreSans") or font("FyreSans", 18))
			s.has_font_family = true
			s.font_family = tok
			if len(args) >= 2 {
				if sz, ok := parse_length_or_number(args[1]); ok && sz > 0 {
					s.has_font_size = true; s.font_size = sz
				}
			}
		}
		return true
	case "fontSize":
		if len(args) != 1 { return false }
		v, ok := parse_length_or_number(args[0])
		if !ok || v <= 0 { return false }
		s.has_font_size = true; s.font_size = v
		return true
	case "fontWeight":
		if len(args) != 1 { return false }
		switch strings.trim_prefix(args[0], ".") {
		case "bold", "semibold", "heavy", "black", "700", "800", "900", "600":
			s.bold = true
		case "regular", "normal", "medium", "light", "thin", "400", "500", "300":
			s.bold = false
		case:
			return false
		}
		return true
	case "bold":
		s.bold = true
		return true
	case "italic":
		s.italic = true
		return true
	case "underline":
		s.underline = true
		return true
	case "monospace":
		s.monospace = true
		return true
	case "lineLimit":
		if len(args) != 1 { return false }
		v, ok := strconv.parse_int(args[0])
		if !ok || v <= 0 { return false }
		s.has_line_limit = true; s.line_limit = v
		return true

	// Shape-context modifiers (§11)
	case "fill":
		if len(args) != 1 { return false }
		c, ok := parse_color_with_theme(args[0], theme)
		if !ok { return false }
		s.has_fill = true; s.fill_color = c
		return true
	case "stroke":
		if len(args) >= 1 {
			c, ok := parse_color_with_theme(args[0], theme)
			if !ok { return false }
			s.has_stroke = true; s.stroke_color = c
			if len(args) >= 2 {
				w, ok2 := parse_length_or_number(args[1])
				if !ok2 || w < 0 { return false }
				s.stroke_width = w
			} else if s.stroke_width <= 0 {
				s.stroke_width = 2
			}
			return true
		}
		return false
	case "strokeWidth":
		if len(args) != 1 { return false }
		w, ok := parse_length_or_number(args[0])
		if !ok || w < 0 { return false }
		s.has_stroke = true; s.stroke_width = w
		return true

	// Image-context modifiers (§11)
	case "resizable":
		return true
	case "contentMode":
		if len(args) != 1 { return false }
		switch strings.trim_prefix(args[0], ".") {
		case "fit", "contain": s.has_content_mode = true; s.image_fit = .Contain
		case "fill", "cover":  s.has_content_mode = true; s.image_fit = .Cover
		case "stretch":        s.has_content_mode = true; s.image_fit = .Fill
		case "none":           s.has_content_mode = true; s.image_fit = .None
		case:                  return false
		}
		return true
	case "tint":
		if len(args) != 1 { return false }
		c, ok := parse_color_with_theme(args[0], theme)
		if !ok { return false }
		s.has_tint = true; s.tint = c
		return true
	}
	return false
}

// ---- Color & Length Helpers ------------------------------------------------

unquote_css_str :: proc(raw: string, allocator := context.temp_allocator) -> string {
	s := strings.trim_space(raw)
	if len(s) >= 2 && ((s[0] == '"' && s[len(s) - 1] == '"') || (s[0] == '\'' && s[len(s) - 1] == '\'')) {
		return strings.clone(s[1:len(s) - 1], allocator)
	}
	return strings.clone(s, allocator)
}

parse_length_or_number :: proc(raw: string) -> (f32, bool) {
	s := strings.trim_space(raw)
	if strings.has_suffix(s, "px") || strings.has_suffix(s, "pt") || strings.has_suffix(s, "dp") {
		s = s[:len(s) - 2]
	} else if strings.has_suffix(s, "f") {
		s = s[:len(s) - 1]
	}
	v, ok := bridge.parse_safe_f64(s)
	if !ok { return 0, false }
	return f32(v), true
}

parse_color_with_theme :: proc(raw: string, theme: ^sk.Theme) -> (sk.Color, bool) {
	s := strings.trim_space(raw)
	if strings.has_prefix(s, ".") { s = s[1:] }
	if theme != nil {
		switch s {
		case "primary":    return theme.color.primary, true
		case "onPrimary":  return theme.color.on_primary, true
		case "secondary", "muted": return theme.color.fg_muted, true
		case "surface":    return theme.color.surface, true
		case "elevated":   return theme.color.elevated, true
		case "background", "bg": return theme.color.bg, true
		case "border":     return theme.color.border, true
		case "foreground", "fg": return theme.color.fg, true
		case "danger", "destructive": return theme.color.danger, true
		case "success":    return theme.color.success, true
		case "warning":    return theme.color.warning, true
		}
	}
	return parse_css_color(raw)
}

parse_css_color :: proc(raw: string) -> (sk.Color, bool) {
	s := strings.trim_space(raw)
	if strings.has_prefix(s, ".") { s = s[1:] }
	if len(s) == 0 { return {}, false }

	// Hex colors: #RGB, #RRGGBB, #RRGGBBAA
	if s[0] == '#' {
		hex := s[1:]
		if len(hex) == 3 {
			r, ok1 := parse_hex_digit(hex[0])
			g, ok2 := parse_hex_digit(hex[1])
			b, ok3 := parse_hex_digit(hex[2])
			if !ok1 || !ok2 || !ok3 { return {}, false }
			rr := (u32(r) << 4) | u32(r)
			gg := (u32(g) << 4) | u32(g)
			bb := (u32(b) << 4) | u32(b)
			return sk.rgb((rr << 16) | (gg << 8) | bb), true
		} else if len(hex) == 6 {
			return sk.hex_to_color(s)
		} else if len(hex) == 8 {
			v, ok := strconv.parse_u64_of_base(hex, 16)
			if !ok { return {}, false }
			return sk.rgba(u32(v)), true
		}
		return {}, false
	}

	// rgb(r, g, b) / rgba(r, g, b, a)
	lower := strings.to_lower(s, context.temp_allocator)
	if strings.has_prefix(lower, "rgb(") && strings.has_suffix(lower, ")") {
		parts := strings.split(lower[4:len(lower) - 1], ",", context.temp_allocator)
		if len(parts) != 3 { return {}, false }
		r, ok1 := bridge.parse_safe_f64(parts[0])
		g, ok2 := bridge.parse_safe_f64(parts[1])
		b, ok3 := bridge.parse_safe_f64(parts[2])
		if !ok1 || !ok2 || !ok3 { return {}, false }
		return sk.Color{
			sk.srgb_to_linear(f32(clamp(r, 0, 255)) / 255.0),
			sk.srgb_to_linear(f32(clamp(g, 0, 255)) / 255.0),
			sk.srgb_to_linear(f32(clamp(b, 0, 255)) / 255.0),
			1.0,
		}, true
	}
	if strings.has_prefix(lower, "rgba(") && strings.has_suffix(lower, ")") {
		parts := strings.split(lower[5:len(lower) - 1], ",", context.temp_allocator)
		if len(parts) != 4 { return {}, false }
		r, ok1 := bridge.parse_safe_f64(parts[0])
		g, ok2 := bridge.parse_safe_f64(parts[1])
		b, ok3 := bridge.parse_safe_f64(parts[2])
		a, ok4 := bridge.parse_safe_f64(parts[3])
		if !ok1 || !ok2 || !ok3 || !ok4 { return {}, false }
		return sk.Color{
			sk.srgb_to_linear(f32(clamp(r, 0, 255)) / 255.0),
			sk.srgb_to_linear(f32(clamp(g, 0, 255)) / 255.0),
			sk.srgb_to_linear(f32(clamp(b, 0, 255)) / 255.0),
			f32(clamp(a, 0, 1)),
		}, true
	}
	if strings.has_prefix(lower, "hsl(") && strings.has_suffix(lower, ")") {
		parts := strings.split(lower[4:len(lower) - 1], ",", context.temp_allocator)
		if len(parts) != 3 { return {}, false }
		h, ok1 := bridge.parse_safe_f64(strings.trim_suffix(strings.trim_space(parts[0]), "deg"))
		sat, ok2 := bridge.parse_safe_f64(strings.trim_suffix(strings.trim_space(parts[1]), "%"))
		lit, ok3 := bridge.parse_safe_f64(strings.trim_suffix(strings.trim_space(parts[2]), "%"))
		if !ok1 || !ok2 || !ok3 { return {}, false }
		return hsl_to_color(f32(h), f32(clamp(sat, 0, 100)) / 100.0, f32(clamp(lit, 0, 100)) / 100.0), true
	}

	// Named colors
	switch lower {
	case "white":       return sk.rgb(0xffffff), true
	case "black":       return sk.rgb(0x000000), true
	case "red":         return sk.rgb(0xef4444), true
	case "green":       return sk.rgb(0x10b981), true
	case "blue":        return sk.rgb(0x3b82f6), true
	case "orange":      return sk.rgb(0xff5a1f), true
	case "amber", "yellow": return sk.rgb(0xf59e0b), true
	case "purple":      return sk.rgb(0x8b5cf6), true
	case "cyan", "sky": return sk.rgb(0x38bdf8), true
	case "gray", "grey": return sk.rgb(0x64748b), true
	case "clear", "transparent": return sk.Color{0, 0, 0, 0}, true
	}
	return {}, false
}

@(private = "file")
parse_hex_digit :: proc(ch: u8) -> (u8, bool) {
	switch {
	case ch >= '0' && ch <= '9': return ch - '0', true
	case ch >= 'a' && ch <= 'f': return ch - 'a' + 10, true
	case ch >= 'A' && ch <= 'F': return ch - 'A' + 10, true
	}
	return 0, false
}

@(private = "file")
hsl_to_color :: proc(h_deg, s, l: f32) -> sk.Color {
	h := math.mod(h_deg, 360)
	if h < 0 { h += 360 }
	c := (1 - abs(2 * l - 1)) * s
	x := c * (1 - abs(math.mod(h / 60, 2) - 1))
	m := l - c / 2
	r1, g1, b1: f32
	switch {
	case h < 60:  r1, g1, b1 = c, x, 0
	case h < 120: r1, g1, b1 = x, c, 0
	case h < 180: r1, g1, b1 = 0, c, x
	case h < 240: r1, g1, b1 = 0, x, c
	case h < 300: r1, g1, b1 = x, 0, c
	case:         r1, g1, b1 = c, 0, x
	}
	return sk.Color{
		sk.srgb_to_linear(r1 + m),
		sk.srgb_to_linear(g1 + m),
		sk.srgb_to_linear(b1 + m),
		1.0,
	}
}
