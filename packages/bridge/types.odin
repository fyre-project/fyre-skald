package fyre_bridge

import "core:strings"

Node_ID :: u64
Tab_ID  :: u64

VSS_GENERIC_MEDIA_TYPE :: "text/vss"

// Exact 9 lowercase reserved VML envelope tags (`SPEC.md` §3.4 — exact case-sensitive match ONLY).
RESERVED_ENVELOPE_TAGS := [9]string{
	"vml", "head", "body", "title", "meta", "link", "script", "style", "template",
}

// Exact 14 standard WAI-ARIA attributes (`SPEC.md` §10.4).
WAI_ARIA_ATTRIBUTES := [14]string{
	"role",
	"aria-label",
	"aria-description",
	"aria-hidden",
	"aria-level",
	"aria-checked",
	"aria-selected",
	"aria-expanded",
	"aria-disabled",
	"aria-valuenow",
	"aria-valuemin",
	"aria-valuemax",
	"aria-valuetext",
	"aria-live",
}

// All 23 canonical `FYRE-*` diagnostic codes (`SPEC.md` §11.1).
DIAG_TAG_UNKNOWN            :: "FYRE-TAG-001"
DIAG_TAG_TYPO               :: "FYRE-TAG-002"
DIAG_TAG_MISSING_SLOT       :: "FYRE-TAG-003"
DIAG_TAG_RESERVED_ENVELOPE  :: "FYRE-TAG-004"
DIAG_MOD_UNKNOWN            :: "FYRE-MOD-001"
DIAG_MOD_INVALID_ARGS       :: "FYRE-MOD-002"
DIAG_MOD_CONTEXT_VIOLATION  :: "FYRE-MOD-003"
DIAG_MOD_SYNTAX_OR_BUDGET   :: "FYRE-MOD-004"
DIAG_ATTR_SANITIZED         :: "FYRE-ATTR-001"
DIAG_VIEW_FAULT             :: "FYRE-VIEW-001"
DIAG_VIEW_CONSTRAINT        :: "FYRE-VIEW-002"
DIAG_EVT_INVALID_JSON       :: "FYRE-EVT-001"
DIAG_EVT_SUPPRESSED         :: "FYRE-EVT-002"
DIAG_BRIDGE_PROTOCOL        :: "FYRE-BRIDGE-001"
DIAG_ENV_DETACHED           :: "FYRE-ENV-001"
DIAG_NAV_MOUNT_TIMEOUT      :: "FYRE-NAV-001"
DIAG_NAV_POP_LEAK           :: "FYRE-NAV-002"
DIAG_NAV_FAILURE            :: "FYRE-NAV-003"
DIAG_LIFECYCLE_CACHE        :: "FYRE-LIFECYCLE-001"
DIAG_FONT_LOAD_FAILED       :: "FYRE-FONT-001"
DIAG_FONT_UNDECODED_WOFF    :: "FYRE-FONT-002"
DIAG_CONSOLE                :: "FYRE-CONSOLE-001"
DIAG_DEVTOOLS               :: "FYRE-DEVTOOLS-001"

ALL_DIAGNOSTIC_CODES := [23]string{
	DIAG_TAG_UNKNOWN,
	DIAG_TAG_TYPO,
	DIAG_TAG_MISSING_SLOT,
	DIAG_TAG_RESERVED_ENVELOPE,
	DIAG_MOD_UNKNOWN,
	DIAG_MOD_INVALID_ARGS,
	DIAG_MOD_CONTEXT_VIOLATION,
	DIAG_MOD_SYNTAX_OR_BUDGET,
	DIAG_ATTR_SANITIZED,
	DIAG_VIEW_FAULT,
	DIAG_VIEW_CONSTRAINT,
	DIAG_EVT_INVALID_JSON,
	DIAG_EVT_SUPPRESSED,
	DIAG_BRIDGE_PROTOCOL,
	DIAG_ENV_DETACHED,
	DIAG_NAV_MOUNT_TIMEOUT,
	DIAG_NAV_POP_LEAK,
	DIAG_NAV_FAILURE,
	DIAG_LIFECYCLE_CACHE,
	DIAG_FONT_LOAD_FAILED,
	DIAG_FONT_UNDECODED_WOFF,
	DIAG_CONSOLE,
	DIAG_DEVTOOLS,
}

// Exact 7 canonical dot-separated capability IDs (`SPEC.md` §8.2).
CAP_CLIPBOARD     :: "fyre.clipboard"
CAP_FILE_PICKER   :: "fyre.filePicker"
CAP_SHARE         :: "fyre.share"
CAP_HAPTICS       :: "fyre.haptics"
CAP_GEOLOCATION   :: "fyre.geolocation"
CAP_MOTION        :: "fyre.motion"
CAP_NOTIFICATIONS :: "fyre.notifications"

Diagnostic_Severity :: enum u8 {
	Info    = 0,
	Warning = 1,
	Error   = 2,
}

Fyre_Diagnostic :: struct {
	code:         string,
	severity:     Diagnostic_Severity,
	category:     string,
	node_summary: string,
	message:      string,
	hint:         string,
}

is_reserved_envelope_tag :: proc(tag_name: string) -> bool {
	for reserved in RESERVED_ENVELOPE_TAGS {
		if tag_name == reserved {
			return true
		}
	}
	return false
}

is_standard_wai_aria_attr :: proc(name: string) -> bool {
	for a in WAI_ARIA_ATTRIBUTES {
		if name == a {
			return true
		}
	}
	return false
}

Node_Kind :: enum u8 {
	Document          = 0,
	Element           = 1,
	Text              = 2,
	Comment           = 3,
	Document_Type     = 4,
	Document_Fragment = 5,
	Template          = 6,
}

INTERACTION_HOVER         :: u32(1 << 0)
INTERACTION_ACTIVE        :: u32(1 << 1)
INTERACTION_FOCUS         :: u32(1 << 2)
INTERACTION_FOCUS_VISIBLE :: u32(1 << 3)
INTERACTION_DISABLED      :: u32(1 << 4)
INTERACTION_CHECKED       :: u32(1 << 5)

KEY_MOD_SHIFT   :: u32(1 << 0)
KEY_MOD_CONTROL :: u32(1 << 1)
KEY_MOD_ALT     :: u32(1 << 2)
KEY_MOD_META    :: u32(1 << 3)
KEY_MOD_REPEAT  :: u32(1 << 4)

Control_State_Schema :: enum u8 {
	None       = 0,
	Text       = 1,
	Checked    = 2,
	Selection  = 3,
	Numeric    = 4,
	Date       = 5,
	Multi_Date = 6,
	Color      = 7,
}

Control_State_None :: struct{}

Control_State_Text :: struct {
	value:           string,
	selection_start: Maybe(i32),
	selection_end:   Maybe(i32),
}

Control_State_Checked :: struct {
	value: bool,
}

Control_State_Selection :: struct {
	values: []string,
}

Control_State_Numeric :: struct {
	value: f64,
	min:   Maybe(f64),
	max:   Maybe(f64),
	step:  Maybe(f64),
}

Control_State_Date :: struct {
	iso8601: string,
}

Control_State_Multi_Date :: struct {
	iso8601_values: []string,
}

Control_State_Color :: struct {
	css_value: string,
}

Control_State :: union #no_nil {
	Control_State_None,
	Control_State_Text,
	Control_State_Checked,
	Control_State_Selection,
	Control_State_Numeric,
	Control_State_Date,
	Control_State_Multi_Date,
	Control_State_Color,
}

control_state_tag :: proc(cs: Control_State) -> u8 {
	switch _ in cs {
	case Control_State_None:       return 0
	case Control_State_Text:       return 1
	case Control_State_Checked:    return 2
	case Control_State_Selection:  return 3
	case Control_State_Numeric:    return 4
	case Control_State_Date:       return 5
	case Control_State_Multi_Date: return 6
	case Control_State_Color:      return 7
	}
	return 0
}

Key_Value :: struct {
	key:   string,
	value: string,
}

Subtree_Node :: struct {
	id:                        Node_ID,
	kind:                      Node_Kind,
	tag_name:                  string,
	text_value:                string,
	attributes:                []Key_Value,
	control_state:             Control_State,
	interaction_states:        u32,
	has_resolved_styles:       bool,
	resolved_style_statements: []string,
	children:                  []Subtree_Node,
}

Scroll_Anchor :: enum u8 {
	Top      = 0,
	Center   = 1,
	Bottom   = 2,
	Leading  = 3,
	Trailing = 4,
	Nearest  = 5,
}

Render_Op_Reset_Document :: struct {
	root: Subtree_Node,
}

Render_Op_Insert_Subtree :: struct {
	parent_id:           Node_ID,
	previous_sibling_id: Maybe(Node_ID),
	node:                Subtree_Node,
}

Render_Op_Remove_Node :: struct {
	node_id: Node_ID,
}

Render_Op_Set_Attribute :: struct {
	node_id: Node_ID,
	name:    string,
	value:   string,
}

Render_Op_Remove_Attribute :: struct {
	node_id: Node_ID,
	name:    string,
}

Render_Op_Set_Text :: struct {
	node_id: Node_ID,
	text:    string,
}

Render_Op_Set_Control_State :: struct {
	node_id:                    Node_ID,
	state:                      Control_State,
	acknowledged_edit_revision: u64,
}

Render_Op_Set_Focus :: struct {
	node_id: Maybe(Node_ID),
}

Render_Op_Set_Interaction_States :: struct {
	node_id: Node_ID,
	states:  u32,
}

Render_Op_Scroll_To :: struct {
	node_id:  Node_ID,
	x:        f64,
	y:        f64,
	animated: bool,
}

Render_Op_Scroll_Into_View :: struct {
	node_id:  Node_ID,
	anchor:   Scroll_Anchor,
	animated: bool,
}

Render_Op_Set_Resolved_Styles :: struct {
	node_id:        Node_ID,
	has_statements: bool,
	statements:     []string,
}

Render_Op_Set_Interned_Styles :: struct {
	node_id: Node_ID,
	indices: []u32,
}

Render_Op :: union {
	Render_Op_Reset_Document,
	Render_Op_Insert_Subtree,
	Render_Op_Remove_Node,
	Render_Op_Set_Attribute,
	Render_Op_Remove_Attribute,
	Render_Op_Set_Text,
	Render_Op_Set_Control_State,
	Render_Op_Set_Focus,
	Render_Op_Set_Interaction_States,
	Render_Op_Scroll_To,
	Render_Op_Scroll_Into_View,
	Render_Op_Set_Resolved_Styles,
	Render_Op_Set_Interned_Styles,
}

Render_Commit :: struct {
	tab_id:       Tab_ID,
	sequence:     u64,
	timestamp_ns: u64,
	style_table:  []string,
	ops:          []Render_Op,
}

// Strictly unidirectional upward InputEvent tags 0..6 ONLY (`SPEC.md` §4.1).
IME_Phase :: enum u8 {
	Start  = 0,
	Update = 1,
	End    = 2,
	Cancel = 3,
}

Input_Activate :: struct {
	node_id: Node_ID,
}

Input_Edit_Control :: struct {
	node_id:       Node_ID,
	state:         Control_State,
	edit_revision: u64,
}

Input_Key :: struct {
	node_id:   Maybe(Node_ID),
	key:       string,
	code:      string,
	is_down:   bool,
	modifiers: u32,
}

Input_IME :: struct {
	node_id: Node_ID,
	phase:   IME_Phase,
	text:    string,
}

Input_Focus :: struct {
	node_id: Maybe(Node_ID),
}

Input_Hover :: struct {
	node_id:     Node_ID,
	is_hovering: bool,
}

Input_Custom_Event :: struct {
	node_id:     Node_ID,
	name:        string,
	detail_json: Maybe(string),
}

Input_Event :: union {
	Input_Activate,
	Input_Edit_Control,
	Input_Key,
	Input_IME,
	Input_Focus,
	Input_Hover,
	Input_Custom_Event,
}

Navigation_Kind :: enum u8 {
	Committed               = 0,
	Same_Document_Push      = 1,
	Same_Document_Replace   = 2,
	Same_Document_Traverse  = 3,
}

Presentation_Hint :: enum u8 {
	None              = 0,
	Push              = 1,
	Replace           = 2,
	Sheet             = 3,
	Full_Screen_Cover = 4,
	Pop_To_Root       = 5,
}

Navigation_Event :: struct {
	tab_id:            Tab_ID,
	kind:              Navigation_Kind,
	url:               string,
	title:             Maybe(string),
	entry_index:       i32,
	entry_key:         string,
	presentation_hint: Presentation_Hint,
}

Navigation_Failure :: struct {
	tab_id:      Tab_ID,
	url:         string,
	message:     string,
	status_code: Maybe(i32),
	is_offline:  bool,
}

Connection_State_Tag :: enum u8 {
	Launch       = 0,
	Connecting   = 1,
	Connected    = 2,
	Disconnected = 3,
	Error        = 4,
}

Connection_State :: struct {
	tag:     Connection_State_Tag,
	reason:  Maybe(string),
	failure: Maybe(Navigation_Failure),
}

Dialog_Kind :: enum u8 {
	Alert   = 0,
	Confirm = 1,
	Prompt  = 2,
}

Dialog_Request :: struct {
	id:           u64,
	tab_id:       Tab_ID,
	kind:         Dialog_Kind,
	message:      string,
	default_text: string,
}

Dialog_Response :: struct {
	accepted: bool,
	text:     Maybe(string),
}

Console_Level :: enum u8 {
	Debug = 0,
	Log   = 1,
	Info  = 2,
	Warn  = 3,
	Error = 4,
}

Console_Event :: struct {
	level:   Console_Level,
	message: string,
}

Font_Style :: enum u8 {
	Normal  = 0,
	Italic  = 1,
	Oblique = 2,
}

Font_Display :: enum u8 {
	Auto     = 0,
	Block    = 1,
	Swap     = 2,
	Fallback = 3,
	Optional = 4,
}

Font_Face_Payload :: struct {
	node_id:    Node_ID,
	family:     string,
	weight:     u16,
	style:      Font_Style,
	display:    Font_Display,
	src_url:    Maybe(string),
	font_bytes: Maybe([]u8),
}

Client_Profile :: struct {
	dialect:    string,
	media_type: string,
	params:     []Key_Value,
}

Dialect_Capabilities :: struct {
	dialect:             string,
	supported_elements:  []string,
	supported_modifiers: []string,
	has_signature_probe: bool,
}

// Physical CSS Environment Variables Level 1 clockwise order (`SPEC.md` §4.1).
CSS_Env :: struct {
	safe_area_top:    f64,
	safe_area_right:  f64,
	safe_area_bottom: f64,
	safe_area_left:   f64,
	keyboard_height:  f64,
}

Color_Scheme :: enum u8 {
	Light  = 0,
	Dark   = 1,
	System = 2,
}

User_Preferences :: struct {
	color_scheme:   Color_Scheme,
	reduced_motion: bool,
	high_contrast:  bool,
}

Reachability_State :: struct {
	is_connected:   bool,
	is_expensive:   bool,
	is_constrained: bool,
	interface_kind: string,
}

Element_Definition_Spec :: struct {
	tag_name:                   string,
	observed_attributes:        []string,
	form_associated:            bool,
	control_state_schema:       Control_State_Schema,
	default_aria_role:          string,
	template_slots:             []string,
	context_specific_modifiers: bool,
	js_properties:              []string,
	js_methods:                 []string,
	dispatched_events:          []string,
}

Dialect_Manifest :: struct {
	dialect:          string,
	content_type:     string,
	vss_media_type:   string,
	elements:         []Element_Definition_Spec,
	modifiers:        []string,
	native_functions: []string,
	capability_ids:   []string,
}

DevTools_Options :: struct {
	enabled:    bool,
	host:       string,
	port:       u16,
	enable_mcp: bool,
	mcp_port:   u16,
}

DevTools_Info :: struct {
	active:        bool,
	inspector_url: string,
	frontend_url:  string,
	mcp_url:       string,
	port:          u16,
}

Lifecycle_Kind :: enum u8 {
	Launch       = 0,
	Connecting   = 1,
	Disconnected = 2,
	Error        = 3,
}

Lifecycle_Presentation :: enum u8 {
	Automatic = 0,
	Overlay   = 1,
	Replace   = 2,
}

Lifecycle_Template :: struct {
	kind:         Lifecycle_Kind,
	presentation: Lifecycle_Presentation,
	node:         Subtree_Node,
}

Stylesheet_Link :: struct {
	href:        string,
	media_type:  Maybe(string),
	media_query: Maybe(string),
}

Inline_Style_Block :: struct {
	media_type: Maybe(string),
	body:       string,
}

Envelope_Result :: struct {
	root:                Subtree_Node,
	title:               Maybe(string),
	stylesheet_links:    []Stylesheet_Link,
	inline_styles:       []Inline_Style_Block,
	font_faces:          []Font_Face_Payload,
	lifecycle_templates: []Lifecycle_Template,
}

VSS_Stylesheet_Source :: struct {
	url:          string,
	content_type: Maybe(string),
	body:         string,
}

VSS_Media_Env :: struct {
	viewport_width:  f64,
	viewport_height: f64,
	scale_factor:    f64,
	color_scheme:    Color_Scheme,
	reduced_motion:  bool,
	high_contrast:   bool,
	profile:         Maybe(Client_Profile),
}

VSS_Resolve_Request :: struct {
	root:          Subtree_Node,
	stylesheets:   []VSS_Stylesheet_Source,
	registry:      map[string]VSS_Stylesheet_Source,
	inline_blocks: []Inline_Style_Block,
	env:           VSS_Media_Env,
	capabilities:  Dialect_Capabilities,
}

VSS_Diagnostic :: struct {
	severity: u8,
	message:  string,
}

VSS_Resolve_Result :: struct {
	style_table:        []string,
	node_style_indices: map[Node_ID][]u32,
	font_faces:         []Font_Face_Payload,
	diagnostics:        []VSS_Diagnostic,
}

Host_Summary :: struct {
	is_started:           bool,
	is_shutdown:          bool,
	is_offline:           bool,
	open_tabs:            u32,
	recorded_inputs:      u32,
	recorded_navs:        u32,
	recorded_dialogs:     u32,
	recorded_profiles:    u32,
	recorded_reach:       u32,
	recorded_prefs:       u32,
	recorded_memory:      u32,
	capability_count:     u32,
	layout_update_count:  u64,
	flush_storage_count:  u64,
	resync_request_count: u64,
}

// ---- Lifecycle / Cleanup Helpers (Iterative, Stack-Safe at 2,000+ Depth) ----

free_string_slice :: proc(items: []string, allocator := context.allocator) {
	for s in items {
		delete(s, allocator)
	}
	delete(items, allocator)
}

clone_string_slice :: proc(items: []string, allocator := context.allocator) -> []string {
	if len(items) == 0 { return nil }
	out := make([]string, len(items), allocator)
	for s, i in items {
		out[i] = strings.clone(s, allocator)
	}
	return out
}

free_kv_slice :: proc(items: []Key_Value, allocator := context.allocator) {
	for kv in items {
		delete(kv.key, allocator)
		delete(kv.value, allocator)
	}
	delete(items, allocator)
}

clone_kv_slice :: proc(items: []Key_Value, allocator := context.allocator) -> []Key_Value {
	if len(items) == 0 { return nil }
	out := make([]Key_Value, len(items), allocator)
	for kv, i in items {
		out[i] = Key_Value{
			key   = strings.clone(kv.key, allocator),
			value = strings.clone(kv.value, allocator),
		}
	}
	return out
}

control_state_destroy :: proc(cs: ^Control_State, allocator := context.allocator) {
	switch &v in cs {
	case Control_State_None, Control_State_Checked, Control_State_Numeric:
	case Control_State_Text:
		delete(v.value, allocator)
	case Control_State_Selection:
		free_string_slice(v.values, allocator)
	case Control_State_Date:
		delete(v.iso8601, allocator)
	case Control_State_Multi_Date:
		free_string_slice(v.iso8601_values, allocator)
	case Control_State_Color:
		delete(v.css_value, allocator)
	}
	cs^ = Control_State_None{}
}

control_state_clone :: proc(cs: Control_State, allocator := context.allocator) -> Control_State {
	switch v in cs {
	case Control_State_None:
		return Control_State_None{}
	case Control_State_Text:
		return Control_State_Text{
			value           = strings.clone(v.value, allocator),
			selection_start = v.selection_start,
			selection_end   = v.selection_end,
		}
	case Control_State_Checked:
		return v
	case Control_State_Selection:
		return Control_State_Selection{values = clone_string_slice(v.values, allocator)}
	case Control_State_Numeric:
		return v
	case Control_State_Date:
		return Control_State_Date{iso8601 = strings.clone(v.iso8601, allocator)}
	case Control_State_Multi_Date:
		return Control_State_Multi_Date{iso8601_values = clone_string_slice(v.iso8601_values, allocator)}
	case Control_State_Color:
		return Control_State_Color{css_value = strings.clone(v.css_value, allocator)}
	}
	return Control_State_None{}
}

// Iterative deep teardown of a Subtree_Node — zero recursion, safe at 2,000+ depth.
subtree_node_destroy :: proc(root: ^Subtree_Node, allocator := context.allocator) {
	if root == nil { return }
	stack := make([dynamic][]Subtree_Node, 0, 16, allocator)
	defer delete(stack)

	free_node_own_fields(root, allocator)
	if len(root.children) > 0 {
		append(&stack, root.children)
		root.children = nil
	}
	for len(stack) > 0 {
		slice := pop(&stack)
		for &child in slice {
			free_node_own_fields(&child, allocator)
			if len(child.children) > 0 {
				append(&stack, child.children)
				child.children = nil
			}
		}
		delete(slice, allocator)
	}
}

@(private = "file")
free_node_own_fields :: proc(n: ^Subtree_Node, allocator := context.allocator) {
	delete(n.tag_name, allocator)
	delete(n.text_value, allocator)
	free_kv_slice(n.attributes, allocator)
	control_state_destroy(&n.control_state, allocator)
	free_string_slice(n.resolved_style_statements, allocator)
	n.tag_name = ""
	n.text_value = ""
	n.attributes = nil
	n.has_resolved_styles = false
	n.resolved_style_statements = nil
}

// Iterative deep clone of a Subtree_Node — safe at 2,000+ depth.
subtree_node_clone :: proc(src: ^Subtree_Node, allocator := context.allocator) -> Subtree_Node {
	if src == nil { return {} }
	Frame :: struct {
		src: ^Subtree_Node,
		dst: ^Subtree_Node,
	}
	dst_root := clone_node_shallow(src, allocator)
	if len(src.children) == 0 {
		return dst_root
	}
	stack := make([dynamic]Frame, 0, 16, allocator)
	defer delete(stack)
	append(&stack, Frame{src = src, dst = &dst_root})

	for len(stack) > 0 {
		f := pop(&stack)
		if len(f.src.children) == 0 { continue }
		f.dst.children = make([]Subtree_Node, len(f.src.children), allocator)
		for i in 0 ..< len(f.src.children) {
			f.dst.children[i] = clone_node_shallow(&f.src.children[i], allocator)
			if len(f.src.children[i].children) > 0 {
				append(&stack, Frame{src = &f.src.children[i], dst = &f.dst.children[i]})
			}
		}
	}
	return dst_root
}

@(private = "file")
clone_node_shallow :: proc(n: ^Subtree_Node, allocator := context.allocator) -> Subtree_Node {
	return Subtree_Node{
		id                        = n.id,
		kind                      = n.kind,
		tag_name                  = strings.clone(n.tag_name, allocator),
		text_value                = strings.clone(n.text_value, allocator),
		attributes                = clone_kv_slice(n.attributes, allocator),
		control_state             = control_state_clone(n.control_state, allocator),
		interaction_states        = n.interaction_states,
		has_resolved_styles       = n.has_resolved_styles,
		resolved_style_statements = clone_string_slice(n.resolved_style_statements, allocator),
	}
}

render_op_destroy :: proc(op: ^Render_Op, allocator := context.allocator) {
	switch &v in op {
	case Render_Op_Reset_Document:
		subtree_node_destroy(&v.root, allocator)
	case Render_Op_Insert_Subtree:
		subtree_node_destroy(&v.node, allocator)
	case Render_Op_Remove_Node, Render_Op_Set_Focus, Render_Op_Set_Interaction_States,
	     Render_Op_Scroll_To, Render_Op_Scroll_Into_View:
	case Render_Op_Set_Attribute:
		delete(v.name, allocator)
		delete(v.value, allocator)
	case Render_Op_Remove_Attribute:
		delete(v.name, allocator)
	case Render_Op_Set_Text:
		delete(v.text, allocator)
	case Render_Op_Set_Control_State:
		control_state_destroy(&v.state, allocator)
	case Render_Op_Set_Resolved_Styles:
		free_string_slice(v.statements, allocator)
	case Render_Op_Set_Interned_Styles:
		delete(v.indices, allocator)
	}
}

render_commit_destroy :: proc(c: ^Render_Commit, allocator := context.allocator) {
	free_string_slice(c.style_table, allocator)
	for &op in c.ops {
		render_op_destroy(&op, allocator)
	}
	delete(c.ops, allocator)
	c.style_table = nil
	c.ops = nil
}

input_event_destroy :: proc(ev: ^Input_Event, allocator := context.allocator) {
	switch &v in ev {
	case Input_Activate, Input_Focus, Input_Hover:
	case Input_Edit_Control:
		control_state_destroy(&v.state, allocator)
	case Input_Key:
		delete(v.key, allocator)
		delete(v.code, allocator)
	case Input_IME:
		delete(v.text, allocator)
	case Input_Custom_Event:
		delete(v.name, allocator)
		if dj, ok := v.detail_json.?; ok {
			delete(dj, allocator)
		}
	}
}

navigation_event_destroy :: proc(ev: ^Navigation_Event, allocator := context.allocator) {
	delete(ev.url, allocator)
	if t, ok := ev.title.?; ok { delete(t, allocator) }
	delete(ev.entry_key, allocator)
}

navigation_failure_destroy :: proc(f: ^Navigation_Failure, allocator := context.allocator) {
	delete(f.url, allocator)
	delete(f.message, allocator)
}

connection_state_destroy :: proc(cs: ^Connection_State, allocator := context.allocator) {
	if r, ok := cs.reason.?; ok { delete(r, allocator) }
	if f, ok := cs.failure.?; ok {
		fm := f
		navigation_failure_destroy(&fm, allocator)
	}
}

dialog_request_destroy :: proc(d: ^Dialog_Request, allocator := context.allocator) {
	delete(d.message, allocator)
	delete(d.default_text, allocator)
}

dialog_response_destroy :: proc(r: ^Dialog_Response, allocator := context.allocator) {
	if t, ok := r.text.?; ok { delete(t, allocator) }
}

font_face_payload_destroy :: proc(ff: ^Font_Face_Payload, allocator := context.allocator) {
	delete(ff.family, allocator)
	if u, ok := ff.src_url.?; ok { delete(u, allocator) }
	if b, ok := ff.font_bytes.?; ok { delete(b, allocator) }
}

client_profile_destroy :: proc(p: ^Client_Profile, allocator := context.allocator) {
	delete(p.dialect, allocator)
	delete(p.media_type, allocator)
	free_kv_slice(p.params, allocator)
}

dialect_capabilities_destroy :: proc(c: ^Dialect_Capabilities, allocator := context.allocator) {
	delete(c.dialect, allocator)
	free_string_slice(c.supported_elements, allocator)
	free_string_slice(c.supported_modifiers, allocator)
}

element_definition_spec_destroy :: proc(e: ^Element_Definition_Spec, allocator := context.allocator) {
	delete(e.tag_name, allocator)
	free_string_slice(e.observed_attributes, allocator)
	delete(e.default_aria_role, allocator)
	free_string_slice(e.template_slots, allocator)
	free_string_slice(e.js_properties, allocator)
	free_string_slice(e.js_methods, allocator)
	free_string_slice(e.dispatched_events, allocator)
}

dialect_manifest_destroy :: proc(m: ^Dialect_Manifest, allocator := context.allocator) {
	delete(m.dialect, allocator)
	delete(m.content_type, allocator)
	delete(m.vss_media_type, allocator)
	for &el in m.elements {
		element_definition_spec_destroy(&el, allocator)
	}
	delete(m.elements, allocator)
	free_string_slice(m.modifiers, allocator)
	free_string_slice(m.native_functions, allocator)
	free_string_slice(m.capability_ids, allocator)
}

devtools_info_destroy :: proc(info: ^DevTools_Info, allocator := context.allocator) {
	delete(info.inspector_url, allocator)
	delete(info.frontend_url, allocator)
	delete(info.mcp_url, allocator)
}

envelope_result_destroy :: proc(res: ^Envelope_Result, allocator := context.allocator) {
	subtree_node_destroy(&res.root, allocator)
	if t, ok := res.title.?; ok { delete(t, allocator) }
	for &l in res.stylesheet_links {
		delete(l.href, allocator)
		if mt, ok := l.media_type.?; ok { delete(mt, allocator) }
		if mq, ok := l.media_query.?; ok { delete(mq, allocator) }
	}
	delete(res.stylesheet_links, allocator)
	for &s in res.inline_styles {
		if mt, ok := s.media_type.?; ok { delete(mt, allocator) }
		delete(s.body, allocator)
	}
	delete(res.inline_styles, allocator)
	for &ff in res.font_faces {
		font_face_payload_destroy(&ff, allocator)
	}
	delete(res.font_faces, allocator)
	for &t in res.lifecycle_templates {
		subtree_node_destroy(&t.node, allocator)
	}
	delete(res.lifecycle_templates, allocator)
}

vss_resolve_result_destroy :: proc(res: ^VSS_Resolve_Result, allocator := context.allocator) {
	free_string_slice(res.style_table, allocator)
	for _, indices in res.node_style_indices {
		delete(indices, allocator)
	}
	delete(res.node_style_indices)
	for &ff in res.font_faces {
		font_face_payload_destroy(&ff, allocator)
	}
	delete(res.font_faces, allocator)
	for &d in res.diagnostics {
		delete(d.message, allocator)
	}
	delete(res.diagnostics, allocator)
}
