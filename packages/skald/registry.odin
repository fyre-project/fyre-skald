package fyre_skald

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import bridge "fyre:bridge"
import sk "gui:skald"

// Custom element view builder callback — returns (view, fault_message, ok).
// Returning ok=false simulates/reports a builder failure cleanly isolated as `FYRE-VIEW-001`.
Custom_Element_Builder :: #type proc(
	user: rawptr,
	node: ^bridge.Fyre_Node,
	style: ^Resolved_Style,
	ctx: ^sk.Ctx(Fyre_Skald_Msg),
) -> (sk.View, string, bool)

// Custom native function handler invoked via `crane_mock_host_invoke_native_function`.
Native_Fn_Handler :: #type proc(
	user: rawptr,
	tab_id: bridge.Tab_ID,
	node_id: bridge.Node_ID,
	argument_json: string,
	allocator: runtime.Allocator,
) -> string

Registered_Element :: struct {
	spec:        bridge.Element_Definition_Spec,
	is_builtin:  bool,
	custom_cb:   Custom_Element_Builder,
	custom_user: rawptr,
}

Registered_Native_Fn :: struct {
	name: string,
	cb:   Native_Fn_Handler,
	user: rawptr,
}

// Boot-frozen `Element_Registry` (`SPEC.md` §3.4–§3.5 & §5):
// - Enforces 9 exact lowercase reserved envelope tags (`FYRE-TAG-004`)
// - Accepts PascalCase `<Link>`, `<Title>`, `<Template>`
// - O(1) exact lookup + O(1) lowercase typo suggestion (`FYRE-TAG-002`)
// - 1:1 Manifest Truth: every registered element genuinely renders in `renderer.odin`
Element_Registry :: struct {
	allocator:        runtime.Allocator,
	mutex:            sync.RW_Mutex,
	frozen:           bool,
	elements:         map[string]Registered_Element,
	lowercase_index:  map[string]string, // ascii lowercase -> canonical tag_name
	native_functions: map[string]Registered_Native_Fn,
}

element_registry_init :: proc(r: ^Element_Registry, allocator := context.allocator) {
	r^ = Element_Registry{
		allocator        = allocator,
		elements         = make(map[string]Registered_Element, 96, allocator),
		lowercase_index  = make(map[string]string, 96, allocator),
		native_functions = make(map[string]Registered_Native_Fn, 16, allocator),
	}
	register_builtin_skald_elements(r)
}

element_registry_destroy :: proc(r: ^Element_Registry) {
	sync.rw_mutex_lock(&r.mutex)
	defer sync.rw_mutex_unlock(&r.mutex)
	for k, &el in r.elements {
		delete(k, r.allocator)
		bridge.element_definition_spec_destroy(&el.spec, r.allocator)
	}
	delete(r.elements)
	for k, v in r.lowercase_index {
		delete(k, r.allocator)
		delete(v, r.allocator)
	}
	delete(r.lowercase_index)
	for k, fn in r.native_functions {
		delete(k, r.allocator)
		delete(fn.name, r.allocator)
	}
	delete(r.native_functions)
}

element_registry_freeze :: proc(r: ^Element_Registry) {
	sync.rw_mutex_lock(&r.mutex)
	defer sync.rw_mutex_unlock(&r.mutex)
	r.frozen = true
}

element_registry_is_frozen :: proc(r: ^Element_Registry) -> bool {
	sync.rw_mutex_shared_lock(&r.mutex)
	defer sync.rw_mutex_shared_unlock(&r.mutex)
	return r.frozen
}

// Validates a tag name per `SPEC.md` §3.4. Returns (ok, is_reserved_envelope).
validate_element_tag_name :: proc(tag_name: string) -> (ok: bool, is_reserved: bool) {
	if len(tag_name) == 0 { return false, false }
	if bridge.is_reserved_envelope_tag(tag_name) {
		return false, true
	}
	first := tag_name[0]
	if first >= '0' && first <= '9' { return false, false }
	for i in 0 ..< len(tag_name) {
		b := tag_name[i]
		if b <= 0x20 || b == 0x7F { return false, false }
	}
	return true, false
}

element_registry_register :: proc(
	r: ^Element_Registry,
	spec: bridge.Element_Definition_Spec,
	diag: ^Diagnostics_Hub = nil,
	is_builtin := false,
	custom_cb: Custom_Element_Builder = nil,
	custom_user: rawptr = nil,
) -> bridge.C_Status {
	sync.rw_mutex_lock(&r.mutex)
	defer sync.rw_mutex_unlock(&r.mutex)

	if r.frozen && !is_builtin {
		return .Invalid_Argument
	}
	valid, reserved := validate_element_tag_name(spec.tag_name)
	if !valid {
		if reserved && diag != nil {
			diagnostics_emit(
				diag,
				bridge.DIAG_TAG_RESERVED_ENVELOPE,
				.Error,
				"tag",
				fmt.tprintf("Cannot register lowercase reserved envelope tag <%s> as a dialect Custom Element.", spec.tag_name),
				spec.tag_name,
				"Use PascalCase (e.g. <Link>, <Title>, <Template>) for dialect elements.",
			)
		}
		return .Invalid_Argument
	}

	cloned := clone_element_spec(spec, r.allocator)
	key := strings.clone(spec.tag_name, r.allocator)
	if existing_key, has := delete_existing_element(r, spec.tag_name); has {
		delete(existing_key, r.allocator)
	}
	r.elements[key] = Registered_Element{
		spec        = cloned,
		is_builtin  = is_builtin,
		custom_cb   = custom_cb,
		custom_user = custom_user,
	}

	lower := strings.to_lower(spec.tag_name, r.allocator)
	if prev_val, has_lower := r.lowercase_index[lower]; has_lower {
		delete(prev_val, r.allocator)
		delete(lower, r.allocator)
		r.lowercase_index[strings.to_lower(spec.tag_name, context.temp_allocator)] = strings.clone(spec.tag_name, r.allocator)
	} else {
		r.lowercase_index[lower] = strings.clone(spec.tag_name, r.allocator)
	}
	return .OK
}

@(private = "file")
delete_existing_element :: proc(r: ^Element_Registry, tag_name: string) -> (string, bool) {
	if !(tag_name in r.elements) { return "", false }
	k, el := delete_key(&r.elements, tag_name)
	el_mut := el
	bridge.element_definition_spec_destroy(&el_mut.spec, r.allocator)
	return k, true
}

element_registry_lookup :: proc(r: ^Element_Registry, tag_name: string) -> (el: Registered_Element, found: bool, typo_hint: string) {
	sync.rw_mutex_shared_lock(&r.mutex)
	defer sync.rw_mutex_shared_unlock(&r.mutex)
	if entry, ok := r.elements[tag_name]; ok {
		return entry, true, ""
	}
	lower := strings.to_lower(tag_name, context.temp_allocator)
	if suggestion, ok := r.lowercase_index[lower]; ok {
		return {}, false, suggestion
	}
	return {}, false, ""
}

element_registry_has :: proc(r: ^Element_Registry, tag_name: string) -> bool {
	sync.rw_mutex_shared_lock(&r.mutex)
	defer sync.rw_mutex_shared_unlock(&r.mutex)
	return tag_name in r.elements
}

element_registry_count :: proc(r: ^Element_Registry) -> int {
	sync.rw_mutex_shared_lock(&r.mutex)
	defer sync.rw_mutex_shared_unlock(&r.mutex)
	return len(r.elements)
}

element_registry_register_native_function :: proc(
	r: ^Element_Registry,
	name: string,
	cb: Native_Fn_Handler,
	user: rawptr = nil,
) -> bridge.C_Status {
	sync.rw_mutex_lock(&r.mutex)
	defer sync.rw_mutex_unlock(&r.mutex)
	if r.frozen || len(name) == 0 {
		return .Invalid_Argument
	}
	if name in r.native_functions {
		k, prev := delete_key(&r.native_functions, name)
		delete(k, r.allocator)
		delete(prev.name, r.allocator)
	}
	r.native_functions[strings.clone(name, r.allocator)] = Registered_Native_Fn{
		name = strings.clone(name, r.allocator),
		cb   = cb,
		user = user,
	}
	return .OK
}

element_registry_invoke_native_function :: proc(
	r: ^Element_Registry,
	tab_id: bridge.Tab_ID,
	node_id: bridge.Node_ID,
	name: string,
	arg_json: string,
	allocator := context.allocator,
) -> (string, bool) {
	sync.rw_mutex_shared_lock(&r.mutex)
	fn, ok := r.native_functions[name]
	sync.rw_mutex_shared_unlock(&r.mutex)
	if !ok || fn.cb == nil {
		return "", false
	}
	return fn.cb(fn.user, tab_id, node_id, arg_json, allocator), true
}

// Build sorted, deterministic `Dialect_Manifest` (`SPEC.md` §3.4).
element_registry_build_manifest :: proc(
	r: ^Element_Registry,
	modifiers: []string,
	capability_ids: []string,
	allocator := context.allocator,
) -> bridge.Dialect_Manifest {
	sync.rw_mutex_shared_lock(&r.mutex)
	defer sync.rw_mutex_shared_unlock(&r.mutex)

	tag_names := make([]string, len(r.elements), context.temp_allocator)
	idx := 0
	for k in r.elements {
		tag_names[idx] = k
		idx += 1
	}
	slice.sort(tag_names)

	elems := make([]bridge.Element_Definition_Spec, len(tag_names), allocator)
	for tag, i in tag_names {
		elems[i] = clone_element_spec(r.elements[tag].spec, allocator)
	}

	fn_names := make([]string, len(r.native_functions), allocator)
	fi := 0
	for k in r.native_functions {
		fn_names[fi] = strings.clone(k, allocator)
		fi += 1
	}
	slice.sort(fn_names)

	mods := bridge.clone_string_slice(modifiers, allocator)
	slice.sort(mods)
	caps := bridge.clone_string_slice(capability_ids, allocator)
	slice.sort(caps)

	return bridge.Dialect_Manifest{
		dialect          = strings.clone(DIALECT, allocator),
		content_type     = strings.clone(CONTENT_TYPE, allocator),
		vss_media_type   = strings.clone(VSS_MEDIA_TYPE, allocator),
		elements         = elems,
		modifiers        = mods,
		native_functions = fn_names,
		capability_ids   = caps,
	}
}

element_registry_build_capabilities :: proc(
	r: ^Element_Registry,
	modifiers: []string,
	has_probe := true,
	allocator := context.allocator,
) -> bridge.Dialect_Capabilities {
	sync.rw_mutex_shared_lock(&r.mutex)
	defer sync.rw_mutex_shared_unlock(&r.mutex)

	elems := make([]string, len(r.elements), allocator)
	i := 0
	for k in r.elements {
		elems[i] = strings.clone(k, allocator)
		i += 1
	}
	slice.sort(elems)
	mods := bridge.clone_string_slice(modifiers, allocator)
	slice.sort(mods)
	return bridge.Dialect_Capabilities{
		dialect             = strings.clone(DIALECT, allocator),
		supported_elements  = elems,
		supported_modifiers = mods,
		has_signature_probe = has_probe,
	}
}

@(private = "file")
clone_element_spec :: proc(s: bridge.Element_Definition_Spec, allocator: runtime.Allocator) -> bridge.Element_Definition_Spec {
	return bridge.Element_Definition_Spec{
		tag_name                   = strings.clone(s.tag_name, allocator),
		observed_attributes        = bridge.clone_string_slice(s.observed_attributes, allocator),
		form_associated            = s.form_associated,
		control_state_schema       = s.control_state_schema,
		default_aria_role          = strings.clone(s.default_aria_role, allocator),
		template_slots             = bridge.clone_string_slice(s.template_slots, allocator),
		context_specific_modifiers = s.context_specific_modifiers,
		js_properties              = bridge.clone_string_slice(s.js_properties, allocator),
		js_methods                 = bridge.clone_string_slice(s.js_methods, allocator),
		dispatched_events          = bridge.clone_string_slice(s.dispatched_events, allocator),
	}
}

@(private = "file")
reg :: proc(
	r: ^Element_Registry,
	tag: string,
	role: string,
	attrs: []string = nil,
	form := false,
	schema := bridge.Control_State_Schema.None,
	slots: []string = nil,
	ctx_mods := false,
	events: []string = nil,
) {
	_ = element_registry_register(r, bridge.Element_Definition_Spec{
		tag_name                   = tag,
		observed_attributes        = attrs,
		form_associated            = form,
		control_state_schema       = schema,
		default_aria_role          = role,
		template_slots             = slots,
		context_specific_modifiers = ctx_mods,
		dispatched_events          = events,
	}, nil, true)
}

@(private = "file")
register_builtin_skald_elements :: proc(r: ^Element_Registry) {
	// Layout & Containers (21)
	reg(r, "Col",           "group",      {"spacing", "padding", "alignment", "width", "height"})
	reg(r, "VStack",        "group",      {"spacing", "padding", "alignment", "width", "height"})
	reg(r, "Row",           "group",      {"spacing", "padding", "alignment", "width", "height"})
	reg(r, "HStack",        "group",      {"spacing", "padding", "alignment", "width", "height"})
	reg(r, "WrapRow",       "group",      {"spacing", "lineSpacing", "padding"})
	reg(r, "ZStack",        "group",      {"alignment", "width", "height"})
	reg(r, "Grid",          "grid",       {"columns", "spacing", "padding"})
	reg(r, "Flex",          "group",      {"weight", "minMain"})
	reg(r, "Spacer",        "none",       {"size", "minLength"})
	reg(r, "Divider",       "separator",  {"vertical", "thickness"})
	reg(r, "ScrollView",    "region",     {"axes", "horizontal", "width", "height"})
	reg(r, "SplitView",     "region",     {"firstSize", "direction"})
	reg(r, "Card",          "region",     {"title", "subtitle", "padding", "spacing"})
	reg(r, "Section",       "region",     {"header", "footer", "spacing"})
	reg(r, "Form",          "form",       {"spacing"}, false, .None, nil, false, {"submit"})
	reg(r, "Group",         "group",      {"spacing"})
	reg(r, "ListFrame",     "list",       {"bordered", "divided"})
	reg(r, "FormRow",       "group",      {"label", "labelWidth"})
	reg(r, "SectionHeader", "heading",    {"title"})
	reg(r, "EmptyState",    "status",     {"title", "description"}, false, .None, {"action"})
	reg(r, "Template",      "none",       {"name", "slot"})

	// Typography & Text (7)
	reg(r, "Text",           "text",     {"value", "context", "maxWidth"}, false, .None, nil, true)
	reg(r, "Title",          "heading",  {"value", "level"}, false, .None, nil, true)
	reg(r, "RichText",       "text",     {"maxWidth"}, false, .None, nil, true, {"activate"})
	reg(r, "SelectableText", "text",     {"value", "maxWidth"}, false, .None, nil, true)
	reg(r, "Label",          "text",     {"title", "systemImage", "icon"}, false, .None, nil, true)
	reg(r, "CodeBlock",      "code",     {"language", "value"}, false, .None, nil, true)
	reg(r, "Kbd",            "text",     {"value"})

	// Buttons & Links (3)
	reg(r, "Button",    "button", {"title", "variant", "role", "disabled", "action"}, false, .None, nil, false, {"activate"})
	reg(r, "Link",      "link",   {"destination", "href", "title", "disabled"}, false, .None, nil, false, {"activate"})
	reg(r, "ShareLink", "button", {"item", "url", "title", "subject"}, false, .None, nil, false, {"activate"})

	// Strictly Unidirectional Form Controls (19)
	reg(r, "TextField",        "textbox",    {"value", "placeholder", "disabled", "invalid", "error", "maxChars"}, true, .Text, nil, false, {"input", "change", "submit"})
	reg(r, "TextInput",        "textbox",    {"value", "placeholder", "disabled", "multiline", "wrap", "password", "invalid", "error", "maxChars"}, true, .Text, nil, false, {"input", "change", "submit"})
	reg(r, "SecureField",      "textbox",    {"value", "placeholder", "disabled"}, true, .Text, nil, false, {"input", "change"})
	reg(r, "TextEditor",       "textbox",    {"value", "placeholder", "disabled", "minLines", "maxLines"}, true, .Text, nil, false, {"input", "change"})
	reg(r, "SearchField",      "searchbox",  {"value", "placeholder", "disabled"}, true, .Text, nil, false, {"input", "change", "submit"})
	reg(r, "NumberInput",      "spinbutton", {"value", "min", "max", "step", "decimals", "disabled"}, true, .Numeric, nil, false, {"input", "change"})
	reg(r, "Checkbox",         "checkbox",   {"checked", "label", "disabled"}, true, .Checked, nil, false, {"change"})
	reg(r, "Toggle",           "switch",     {"checked", "isOn", "label", "disabled"}, true, .Checked, nil, false, {"change"})
	reg(r, "Switch",           "switch",     {"checked", "isOn", "label", "disabled"}, true, .Checked, nil, false, {"change"})
	reg(r, "RadioGroup",       "radiogroup", {"value", "options", "direction", "disabled"}, true, .Selection, nil, false, {"change"})
	reg(r, "Select",           "combobox",   {"value", "options", "placeholder", "disabled"}, true, .Selection, nil, false, {"change"})
	reg(r, "Picker",           "combobox",   {"value", "selection", "options", "placeholder", "disabled"}, true, .Selection, nil, false, {"change"})
	reg(r, "Combobox",         "combobox",   {"value", "options", "placeholder", "filter", "freeForm", "disabled"}, true, .Selection, nil, false, {"input", "change"})
	reg(r, "SegmentedControl", "tablist",    {"value", "selected", "options", "disabled"}, true, .Selection, nil, false, {"change"})
	reg(r, "Slider",           "slider",     {"value", "min", "max", "step", "disabled"}, true, .Numeric, nil, false, {"input", "change"})
	reg(r, "Stepper",          "spinbutton", {"value", "min", "max", "step", "label", "steps", "current", "disabled"}, true, .Numeric, nil, false, {"change"})
	reg(r, "Rating",           "slider",     {"value", "max"}, true, .Numeric, nil, false, {"change"})
	reg(r, "DatePicker",       "textbox",    {"value", "placeholder", "disabled"}, true, .Date, nil, false, {"change"})
	reg(r, "TimePicker",       "textbox",    {"value", "placeholder", "minuteStep"}, true, .Text, nil, false, {"change"})
	reg(r, "ColorPicker",      "button",     {"value", "disabled"}, true, .Color, nil, false, {"change"})

	// Indicators & Decorations (10)
	reg(r, "ProgressView", "progressbar", {"value", "total", "indeterminate", "label"})
	reg(r, "ProgressBar",  "progressbar", {"value", "total", "indeterminate"})
	reg(r, "Spinner",      "status",      {"size", "label"})
	reg(r, "Gauge",        "meter",       {"value", "min", "max", "size", "label"})
	reg(r, "Badge",        "status",      {"value", "tone"})
	reg(r, "Chip",         "button",      {"label", "tone"}, false, .None, nil, false, {"dismiss", "activate"})
	reg(r, "Avatar",       "img",         {"initials", "size"})
	reg(r, "Alert",        "alert",       {"title", "description", "tone"})
	reg(r, "Banner",       "status",      {"title", "message", "tone"})
	reg(r, "Toast",        "status",      {"visible", "message", "kind"}, false, .None, nil, false, {"dismiss"})

	// Data, Navigation & Overlays (15)
	reg(r, "List",            "list",         {"virtualCount", "rowHeight", "height", "filter"}, false, .None, nil, false, {"select"})
	reg(r, "VirtualList",     "list",         {"itemCount", "rowHeight", "height", "filter"}, false, .None, nil, false, {"select"})
	reg(r, "Table",           "table",        {"columns", "rowHeight", "height", "selectedRow"}, false, .None, nil, false, {"select", "activate"})
	reg(r, "TableColumn",     "columnheader", {"title", "width", "flex"})
	reg(r, "TableRow",        "row",          {"id", "selected"})
	reg(r, "Tree",            "tree",         {"rows", "selected"}, false, .None, nil, false, {"select", "toggle"})
	reg(r, "TabView",         "tablist",      {"active", "labels"}, false, .None, nil, false, {"change"})
	reg(r, "Tab",             "tab",          {"title", "value", "selected"})
	reg(r, "Breadcrumb",      "navigation",   {"segments", "separator"}, false, .None, nil, false, {"select"})
	reg(r, "Collapsible",     "region",       {"title", "open"}, false, .None, nil, false, {"toggle"})
	reg(r, "DisclosureGroup", "region",       {"title", "isExpanded"}, false, .None, nil, false, {"toggle"})
	reg(r, "Accordion",       "region",       {"openIndex"}, false, .None, nil, false, {"change"})
	reg(r, "Menu",            "menu",         {"title", "items"}, false, .None, nil, false, {"select", "dismiss"})
	reg(r, "Tooltip",         "tooltip",      {"text"})
	reg(r, "Sheet",           "dialog",       {"isPresented", "title"}, false, .None, nil, false, {"dismiss", "close"})
	reg(r, "FullScreenCover", "dialog",       {"isPresented", "title"}, false, .None, nil, false, {"dismiss", "close"})
	reg(r, "Dialog",          "dialog",       {"open", "title", "message"}, false, .None, nil, false, {"dismiss", "close", "confirm"})
	reg(r, "NavigationStack", "navigation",   {"title"})
	reg(r, "NavigationLink",  "link",         {"destination", "href", "title"}, false, .None, nil, false, {"activate"})

	// Graphics, Charts & Media (11)
	reg(r, "Rectangle",        "img",  {"width", "height"}, false, .None, nil, true)
	reg(r, "RoundedRectangle", "img",  {"width", "height", "cornerRadius"}, false, .None, nil, true)
	reg(r, "Circle",           "img",  {"diameter", "radius", "size"}, false, .None, nil, true)
	reg(r, "Capsule",          "img",  {"width", "height"}, false, .None, nil, true)
	reg(r, "Canvas",           "img",  {"width", "height", "scene"}, false, .None, nil, true)
	reg(r, "Sparkline",        "img",  {"values", "width", "height", "max", "fill", "grid", "unit"})
	reg(r, "BarChart",         "img",  {"values", "labels", "width", "height"})
	reg(r, "Image",            "img",  {"src", "name", "width", "height", "fit", "alt"}, false, .None, nil, true)
	reg(r, "AsyncImage",       "img",  {"url", "src", "width", "height", "fit", "alt"}, false, .None, {"phase.empty", "phase.success", "phase.failure"}, true)
	reg(r, "Svg",              "img",  {"src", "asset", "width", "height", "alt"}, false, .None, nil, true)
	reg(r, "FontFace",         "none", {"family", "src", "weight", "style", "display"}, false, .None, nil, false, {"load", "error"})
}
