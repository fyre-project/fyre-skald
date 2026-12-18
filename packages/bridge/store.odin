package fyre_bridge

import "base:runtime"
import "core:fmt"
import "core:strings"

// Hardened, transactional, iterative `Fyre_Node_Store` (`SPEC.md` §4.1 & §4.4):
// - Sequence 0 rejected (`FYRE-BRIDGE-001`)
// - `u64::MAX -> 1` wraparound supported seamlessly
// - Duplicate sequences ignored idempotently; sequence gaps rejected + resync requested
// - Full atomic batch rollback on duplicate ID, ancestor cycle, missing parent/sibling, or 500k cap
// - `Text_Draft_State` preserving UTF-16 selection & IME state across `SetControlState` echoes

Fyre_Node :: struct {
	id:                         Node_ID,
	kind:                       Node_Kind,
	tag:                        string,
	text:                       string,
	attributes:                 map[string]string,
	inline_style:               Maybe(string),
	resolved_styles:            []string,
	control_state:              Control_State,
	has_control_state:          bool,
	interaction_states:         u32,
	parent_id:                  Maybe(Node_ID),
	child_ids:                  [dynamic]Node_ID,
	acknowledged_edit_revision: u64,
}

fyre_node_destroy :: proc(n: ^Fyre_Node, allocator := context.allocator) {
	delete(n.tag, allocator)
	delete(n.text, allocator)
	for k, v in n.attributes {
		delete(k, allocator)
		delete(v, allocator)
	}
	delete(n.attributes)
	if is, ok := n.inline_style.?; ok {
		delete(is, allocator)
	}
	free_string_slice(n.resolved_styles, allocator)
	control_state_destroy(&n.control_state, allocator)
	delete(n.child_ids)
	n^ = {}
}

fyre_node_clone :: proc(src: ^Fyre_Node, allocator := context.allocator) -> Fyre_Node {
	dst := Fyre_Node{
		id                         = src.id,
		kind                       = src.kind,
		tag                        = strings.clone(src.tag, allocator),
		text                       = strings.clone(src.text, allocator),
		attributes                 = make(map[string]string, len(src.attributes), allocator),
		resolved_styles            = clone_string_slice(src.resolved_styles, allocator),
		control_state              = control_state_clone(src.control_state, allocator),
		has_control_state          = src.has_control_state,
		interaction_states         = src.interaction_states,
		parent_id                  = src.parent_id,
		child_ids                  = make([dynamic]Node_ID, len(src.child_ids), allocator),
		acknowledged_edit_revision = src.acknowledged_edit_revision,
	}
	for k, v in src.attributes {
		dst.attributes[strings.clone(k, allocator)] = strings.clone(v, allocator)
	}
	if is, ok := src.inline_style.?; ok {
		dst.inline_style = strings.clone(is, allocator)
	}
	copy(dst.child_ids[:], src.child_ids[:])
	return dst
}

fyre_node_attr :: proc(n: ^Fyre_Node, name: string) -> (string, bool) {
	if n == nil { return "", false }
	val, ok := n.attributes[name]
	return val, ok
}

Scroll_Command_Kind :: enum {
	Scroll_To,
	Scroll_Into_View,
}

Scroll_Command :: struct {
	kind:     Scroll_Command_Kind,
	node_id:  Node_ID,
	x:        f64,
	y:        f64,
	anchor:   Scroll_Anchor,
	animated: bool,
}

Commit_Status :: enum {
	Applied,
	Ignored_Duplicate,
	Rejected,
}

Commit_Reject_Reason :: enum {
	None,
	Zero_Sequence,
	Sequence_Gap,
	Duplicate_Node_ID,
	Cycle_Detected,
	Missing_Parent,
	Missing_Previous_Sibling,
	Node_Limit_Exceeded,
	Style_Index_Out_Of_Bounds,
}

Commit_Outcome :: struct {
	status:          Commit_Status,
	sequence:        u64,
	document_reset:  bool,
	reject_reason:   Commit_Reject_Reason,
	needs_resync:    bool,
	diagnostic:      Maybe(Fyre_Diagnostic),
	inserted_ids:    [dynamic]Node_ID,
	removed_ids:     [dynamic]Node_ID,
	mutated_ids:     [dynamic]Node_ID,
	focus_changed:   bool,
	new_focus_id:    Maybe(Node_ID),
	scroll_commands: [dynamic]Scroll_Command,
}

commit_outcome_destroy :: proc(o: ^Commit_Outcome, allocator := context.allocator) {
	delete(o.inserted_ids)
	delete(o.removed_ids)
	delete(o.mutated_ids)
	delete(o.scroll_commands)
	if d, ok := o.diagnostic.?; ok {
		delete(d.message, allocator)
	}
	o^ = {}
}

// Per-node unidirectional text draft tracking (`SPEC.md` §4.1 & §7.4).
// NEVER mutates DOM attributes locally; tracks local edit_revision, UTF-16 selection & IME composition.
Text_Draft_State :: struct {
	text:                string,
	selection_start:     i32, // UTF-16 code units
	selection_end:       i32, // UTF-16 code units
	ime_composing:       bool,
	ime_preedit:         string,
	local_edit_revision: u64,
}

text_draft_destroy :: proc(d: ^Text_Draft_State, allocator := context.allocator) {
	delete(d.text, allocator)
	delete(d.ime_preedit, allocator)
	d^ = {}
}

// Count UTF-16 code units in a UTF-8 string (BMP = 1 unit, supplementary > 0xFFFF = 2 units).
utf8_to_utf16_len :: proc(s: string) -> i32 {
	units: i32 = 0
	for r in s {
		if r > 0xFFFF {
			units += 2
		} else {
			units += 1
		}
	}
	return units
}

next_commit_sequence :: proc(last: u64) -> u64 {
	if last == max(u64) { return 1 }
	return last + 1
}

Sequence_Check :: enum {
	Valid,
	Duplicate,
	Zero_Invalid,
	Gap,
}

classify_commit_sequence :: proc(last_applied: u64, incoming: u64) -> Sequence_Check {
	if incoming == 0 { return .Zero_Invalid }
	if last_applied == 0 { return .Valid }
	if incoming == next_commit_sequence(last_applied) { return .Valid }
	back_dist: u64
	if incoming <= last_applied {
		back_dist = last_applied - incoming
	} else {
		back_dist = last_applied + (max(u64) - incoming)
	}
	if back_dist < (max(u64) / 2) {
		return .Duplicate
	}
	return .Gap
}

Fyre_Node_Store :: struct {
	allocator:             runtime.Allocator,
	root_id:               Maybe(Node_ID),
	nodes:                 map[Node_ID]^Fyre_Node,
	focused_node_id:       Maybe(Node_ID),
	last_applied_sequence: u64,
	needs_resync:          bool,
	text_drafts:           map[Node_ID]Text_Draft_State,
}

node_store_init :: proc(s: ^Fyre_Node_Store, allocator := context.allocator) {
	s^ = Fyre_Node_Store{
		allocator   = allocator,
		nodes       = make(map[Node_ID]^Fyre_Node, 64, allocator),
		text_drafts = make(map[Node_ID]Text_Draft_State, 16, allocator),
	}
}

node_store_destroy :: proc(s: ^Fyre_Node_Store) {
	for _, node in s.nodes {
		fyre_node_destroy(node, s.allocator)
		free(node, s.allocator)
	}
	delete(s.nodes)
	for _, &draft in s.text_drafts {
		text_draft_destroy(&draft, s.allocator)
	}
	delete(s.text_drafts)
	s.root_id = nil
	s.focused_node_id = nil
}

node_store_clear :: proc(s: ^Fyre_Node_Store) {
	for _, node in s.nodes {
		fyre_node_destroy(node, s.allocator)
		free(node, s.allocator)
	}
	clear(&s.nodes)
	for _, &draft in s.text_drafts {
		text_draft_destroy(&draft, s.allocator)
	}
	clear(&s.text_drafts)
	s.root_id = nil
	s.focused_node_id = nil
}

node_store_get :: proc(s: ^Fyre_Node_Store, id: Node_ID) -> (^Fyre_Node, bool) {
	n, ok := s.nodes[id]
	return n, ok
}

node_store_count :: proc(s: ^Fyre_Node_Store) -> int {
	return len(s.nodes)
}

node_store_shrink_if_needed :: proc(s: ^Fyre_Node_Store) {
	shrink(&s.nodes)
	shrink(&s.text_drafts)
}

// Records a strictly unidirectional local edit (bumps `local_edit_revision`, NEVER mutates DOM attributes).
node_store_record_local_text_edit :: proc(
	s: ^Fyre_Node_Store,
	node_id: Node_ID,
	new_text: string,
	sel_start: i32 = -1,
	sel_end: i32 = -1,
) -> (edit_revision: u64, sel_s: i32, sel_e: i32) {
	draft, exists := s.text_drafts[node_id]
	if exists {
		delete(draft.text, s.allocator)
	}
	draft.local_edit_revision += 1
	draft.text = strings.clone(new_text, s.allocator)
	u16_len := utf8_to_utf16_len(new_text)
	draft.selection_start = u16_len if sel_start < 0 else clamp(sel_start, 0, u16_len)
	draft.selection_end   = draft.selection_start if sel_end < 0 else clamp(sel_end, 0, u16_len)
	s.text_drafts[node_id] = draft
	return draft.local_edit_revision, draft.selection_start, draft.selection_end
}

node_store_update_ime_draft :: proc(s: ^Fyre_Node_Store, node_id: Node_ID, phase: IME_Phase, text: string) {
	draft, exists := s.text_drafts[node_id]
	if exists {
		delete(draft.ime_preedit, s.allocator)
	}
	switch phase {
	case .Start, .Update:
		draft.ime_composing = true
		draft.ime_preedit = strings.clone(text, s.allocator)
	case .End, .Cancel:
		draft.ime_composing = false
		draft.ime_preedit = ""
	}
	s.text_drafts[node_id] = draft
}

node_store_displayed_text :: proc(s: ^Fyre_Node_Store, node_id: Node_ID) -> (string, i32, i32) {
	if draft, ok := s.text_drafts[node_id]; ok {
		return draft.text, draft.selection_start, draft.selection_end
	}
	if node, ok := s.nodes[node_id]; ok {
		if node.has_control_state {
			if t, is_txt := node.control_state.(Control_State_Text); is_txt {
				u16_len := utf8_to_utf16_len(t.value)
				ss := t.selection_start.? or_else u16_len
				se := t.selection_end.? or_else ss
				return t.value, ss, se
			}
		}
		if val, has_val := node.attributes["value"]; has_val {
			u16_len := utf8_to_utf16_len(val)
			return val, u16_len, u16_len
		}
	}
	return "", 0, 0
}

// Reconcile incoming `SetControlState` against local `Text_Draft_State` (`SPEC.md` §4.1 & `fyre-tck`):
// - `ack_rev == 0`: authoritative host override -> immediately overwrite local draft & selection
// - `0 < ack_rev < local_edit_revision`: stale echo -> ignore (preserve newer local draft & cursor)
// - `ack_rev >= local_edit_revision`: acknowledged match -> preserve local cursor & IME composition
@(private = "file")
reconcile_text_draft :: proc(s: ^Fyre_Node_Store, node_id: Node_ID, cs: Control_State, ack_rev: u64) {
	t, is_txt := cs.(Control_State_Text)
	if !is_txt { return }

	draft, has_draft := s.text_drafts[node_id]
	if ack_rev == 0 {
		// Authoritative server override wins immediately.
		if has_draft {
			delete(draft.text, s.allocator)
			delete(draft.ime_preedit, s.allocator)
		}
		u16_len := utf8_to_utf16_len(t.value)
		ss := t.selection_start.? or_else u16_len
		se := t.selection_end.? or_else ss
		s.text_drafts[node_id] = Text_Draft_State{
			text                = strings.clone(t.value, s.allocator),
			selection_start     = clamp(ss, 0, u16_len),
			selection_end       = clamp(se, 0, u16_len),
			ime_composing       = false,
			ime_preedit         = "",
			local_edit_revision = draft.local_edit_revision if has_draft else 0,
		}
		return
	}

	if has_draft && ack_rev < draft.local_edit_revision {
		// Stale echo from an earlier edit — keep newer local text & cursor untouched.
		return
	}

	// Matching or newer acknowledgement: preserve local cursor & IME state if text matches.
	if has_draft && draft.text == t.value {
		return
	}
	if has_draft {
		delete(draft.text, s.allocator)
	}
	u16_len := utf8_to_utf16_len(t.value)
	ss := clamp(draft.selection_start, 0, u16_len) if has_draft else (t.selection_start.? or_else u16_len)
	se := clamp(draft.selection_end, 0, u16_len) if has_draft else (t.selection_end.? or_else ss)
	draft.text = strings.clone(t.value, s.allocator)
	draft.selection_start = ss
	draft.selection_end = se
	s.text_drafts[node_id] = draft
}

// Undo entry for strict atomic rollback of every op in a `Render_Commit`.
@(private = "file")
Undo_Kind :: enum {
	Replace_All,
	Insert_Subtree,
	Remove_Subtree,
	Set_Attribute,
	Set_Text,
	Set_Control_State,
	Set_Focus,
	Set_Interaction_States,
	Set_Resolved_Styles,
}

@(private = "file")
Undo_Entry :: struct {
	kind:               Undo_Kind,
	node_id:            Node_ID,
	parent_id:          Maybe(Node_ID),
	insert_index:       int,
	old_root:           Maybe(Node_ID),
	old_focus:          Maybe(Node_ID),
	old_nodes_map:      map[Node_ID]^Fyre_Node,
	inserted_ids:       [dynamic]Node_ID,
	removed_nodes:      [dynamic]^Fyre_Node,
	attr_name:          string,
	had_old_attr:       bool,
	old_attr_value:     string,
	old_inline_style:   Maybe(string),
	old_text:           string,
	old_control_state:  Control_State,
	old_has_cs:         bool,
	old_ack_rev:        u64,
	old_draft_existed:  bool,
	old_draft:          Text_Draft_State,
	old_interactions:   u32,
	old_styles:         []string,
}

node_store_apply_commit :: proc(s: ^Fyre_Node_Store, commit: ^Render_Commit, is_resync := false) -> Commit_Outcome {
	out := Commit_Outcome{
		sequence        = commit.sequence,
		inserted_ids    = make([dynamic]Node_ID, 0, 8, s.allocator),
		removed_ids     = make([dynamic]Node_ID, 0, 8, s.allocator),
		mutated_ids     = make([dynamic]Node_ID, 0, 8, s.allocator),
		scroll_commands = make([dynamic]Scroll_Command, 0, 4, s.allocator),
	}

	if !is_resync {
		switch classify_commit_sequence(s.last_applied_sequence, commit.sequence) {
		case .Zero_Invalid:
			s.needs_resync = true
			out.status = .Rejected
			out.reject_reason = .Zero_Sequence
			out.needs_resync = true
			out.diagnostic = Fyre_Diagnostic{
				code     = DIAG_BRIDGE_PROTOCOL,
				severity = .Error,
				category = "bridge",
				message  = strings.clone("Rejected RenderCommit with reserved sequence 0; requesting resync.", s.allocator),
			}
			return out
		case .Duplicate:
			out.status = .Ignored_Duplicate
			return out
		case .Gap:
			s.needs_resync = true
			out.status = .Rejected
			out.reject_reason = .Sequence_Gap
			out.needs_resync = true
			out.diagnostic = Fyre_Diagnostic{
				code     = DIAG_BRIDGE_PROTOCOL,
				severity = .Error,
				category = "bridge",
				message  = fmt.aprintf("RenderCommit sequence gap: expected %d, got %d; requesting resync.", next_commit_sequence(s.last_applied_sequence), commit.sequence, allocator = s.allocator),
			}
			return out
		case .Valid:
		}
	} else if commit.sequence == 0 {
		s.needs_resync = true
		out.status = .Rejected
		out.reject_reason = .Zero_Sequence
		out.needs_resync = true
		out.diagnostic = Fyre_Diagnostic{
			code     = DIAG_BRIDGE_PROTOCOL,
			severity = .Error,
			category = "bridge",
			message  = strings.clone("Rejected resync RenderCommit with reserved sequence 0.", s.allocator),
		}
		return out
	}

	undo_log := make([dynamic]Undo_Entry, 0, len(commit.ops), s.allocator)
	defer {
		// On success, free only undo metadata owned solely by the log (not live nodes).
		for &u in undo_log {
			cleanup_undo_entry_committed(&u, s.allocator)
		}
		delete(undo_log)
	}

	for &op in commit.ops {
		reason := apply_single_op(s, &op, commit.style_table, &undo_log, &out)
		if reason != .None {
			// Roll back every prior op in reverse order — zero partial state mutation!
			rollback_undo_log(s, &undo_log)
			clear(&undo_log)
			clear(&out.inserted_ids)
			clear(&out.removed_ids)
			clear(&out.mutated_ids)
			clear(&out.scroll_commands)
			out.document_reset = false
			out.focus_changed = false
			out.status = .Rejected
			out.reject_reason = reason
			out.needs_resync = true
			s.needs_resync = true
			out.diagnostic = Fyre_Diagnostic{
				code     = DIAG_BRIDGE_PROTOCOL,
				severity = .Error,
				category = "bridge",
				message  = fmt.aprintf("Atomic RenderCommit #%d failed (%v) and rolled back.", commit.sequence, reason, allocator = s.allocator),
			}
			return out
		}
	}

	s.last_applied_sequence = commit.sequence
	s.needs_resync = false
	out.status = .Applied
	return out
}

@(private = "file")
validate_subtree_ids :: proc(
	s: ^Fyre_Node_Store,
	root: ^Subtree_Node,
	check_existing: bool,
	ancestor_parent: Maybe(Node_ID),
) -> (count: int, reason: Commit_Reject_Reason) {
	seen := make(map[Node_ID]struct{}, 32, s.allocator)
	defer delete(seen)
	stack := make([dynamic]^Subtree_Node, 0, 32, s.allocator)
	defer delete(stack)

	// Build ancestor chain set if inserting under an existing parent to distinguish cycle vs duplicate.
	ancestors := make(map[Node_ID]struct{}, 16, s.allocator)
	defer delete(ancestors)
	if pid, has_p := ancestor_parent.?; has_p {
		cur := pid
		for {
			ancestors[cur] = {}
			n, ok := s.nodes[cur]
			if !ok { break }
			if next_p, hp := n.parent_id.?; hp {
				cur = next_p
			} else {
				break
			}
		}
	}

	append(&stack, root)
	for len(stack) > 0 {
		node := pop(&stack)
		if node.id in seen {
			return 0, .Duplicate_Node_ID
		}
		if check_existing {
			if node.id in ancestors {
				return 0, .Cycle_Detected
			}
			if node.id in s.nodes {
				return 0, .Duplicate_Node_ID
			}
		}
		seen[node.id] = {}
		count += 1
		if count > MAX_TREE_NODES {
			return 0, .Node_Limit_Exceeded
		}
		for i := len(node.children) - 1; i >= 0; i -= 1 {
			append(&stack, &node.children[i])
		}
	}
	return count, .None
}

@(private = "file")
materialize_subtree_into_store :: proc(
	s: ^Fyre_Node_Store,
	root: ^Subtree_Node,
	parent_id: Maybe(Node_ID),
	inserted_out: ^[dynamic]Node_ID,
) {
	Item :: struct {
		src:       ^Subtree_Node,
		parent_id: Maybe(Node_ID),
	}
	stack := make([dynamic]Item, 0, 32, s.allocator)
	defer delete(stack)
	append(&stack, Item{src = root, parent_id = parent_id})

	for len(stack) > 0 {
		it := pop(&stack)
		src := it.src
		n := new(Fyre_Node, s.allocator)
		n^ = Fyre_Node{
			id                 = src.id,
			kind               = src.kind,
			tag                = strings.clone(src.tag_name, s.allocator),
			text               = strings.clone(src.text_value, s.allocator),
			attributes         = make(map[string]string, len(src.attributes), s.allocator),
			resolved_styles    = clone_string_slice(src.resolved_style_statements, s.allocator),
			control_state      = control_state_clone(src.control_state, s.allocator),
			has_control_state  = control_state_tag(src.control_state) != 0,
			interaction_states = src.interaction_states,
			parent_id          = it.parent_id,
			child_ids          = make([dynamic]Node_ID, len(src.children), s.allocator),
		}
		for kv in src.attributes {
			if prev, exists := n.attributes[kv.key]; exists {
				delete(prev, s.allocator)
				n.attributes[kv.key] = strings.clone(kv.value, s.allocator)
			} else {
				n.attributes[strings.clone(kv.key, s.allocator)] = strings.clone(kv.value, s.allocator)
			}
			if kv.key == "style" {
				if prev_is, ok := n.inline_style.?; ok { delete(prev_is, s.allocator) }
				n.inline_style = strings.clone(kv.value, s.allocator)
			}
		}
		for i in 0 ..< len(src.children) {
			n.child_ids[i] = src.children[i].id
		}
		s.nodes[n.id] = n
		append(inserted_out, n.id)

		for i := len(src.children) - 1; i >= 0; i -= 1 {
			append(&stack, Item{src = &src.children[i], parent_id = n.id})
		}
	}
}

@(private = "file")
apply_single_op :: proc(
	s: ^Fyre_Node_Store,
	op: ^Render_Op,
	style_table: []string,
	undo: ^[dynamic]Undo_Entry,
	out: ^Commit_Outcome,
) -> Commit_Reject_Reason {
	switch &v in op {
	case Render_Op_Reset_Document:
		_, reason := validate_subtree_ids(s, &v.root, false, nil)
		if reason != .None { return reason }
		old_map := s.nodes
		old_root := s.root_id
		old_focus := s.focused_node_id
		s.nodes = make(map[Node_ID]^Fyre_Node, 64, s.allocator)
		s.root_id = v.root.id
		s.focused_node_id = nil
		materialize_subtree_into_store(s, &v.root, nil, &out.inserted_ids)
		// Clear stale text drafts from previous document on reset.
		for _, &draft in s.text_drafts {
			text_draft_destroy(&draft, s.allocator)
		}
		clear(&s.text_drafts)
		out.document_reset = true
		append(undo, Undo_Entry{
			kind          = .Replace_All,
			old_root      = old_root,
			old_focus     = old_focus,
			old_nodes_map = old_map,
		})

	case Render_Op_Insert_Subtree:
		parent, has_parent := s.nodes[v.parent_id]
		if !has_parent { return .Missing_Parent }
		insert_idx := len(parent.child_ids)
		if prev_id, has_prev := v.previous_sibling_id.?; has_prev {
			found := false
			for cid, i in parent.child_ids {
				if cid == prev_id {
					insert_idx = i + 1
					found = true
					break
				}
			}
			if !found { return .Missing_Previous_Sibling }
		}
		cnt, reason := validate_subtree_ids(s, &v.node, true, v.parent_id)
		if reason != .None { return reason }
		if len(s.nodes) + cnt > MAX_TREE_NODES { return .Node_Limit_Exceeded }

		inserted := make([dynamic]Node_ID, 0, cnt, s.allocator)
		materialize_subtree_into_store(s, &v.node, v.parent_id, &inserted)
		inject_at(&parent.child_ids, insert_idx, v.node.id)
		for id in inserted { append(&out.inserted_ids, id) }
		append(undo, Undo_Entry{
			kind         = .Insert_Subtree,
			node_id      = v.node.id,
			parent_id    = v.parent_id,
			insert_index = insert_idx,
			inserted_ids = inserted,
		})

	case Render_Op_Remove_Node:
		target, exists := s.nodes[v.node_id]
		if !exists { return .None }
		parent_id := target.parent_id
		old_root := s.root_id
		old_focus := s.focused_node_id
		idx_in_parent := -1
		if pid, hp := parent_id.?; hp {
			if pnode, pok := s.nodes[pid]; pok {
				for cid, i in pnode.child_ids {
					if cid == v.node_id {
						idx_in_parent = i
						ordered_remove(&pnode.child_ids, i)
						break
					}
				}
			}
		}
		if r_id, hr := s.root_id.?; hr && r_id == v.node_id {
			s.root_id = nil
		}
		// Iterative DFS removal — safe at 2,000+ depth.
		removed := make([dynamic]^Fyre_Node, 0, 8, s.allocator)
		stack := make([dynamic]Node_ID, 0, 16, s.allocator)
		defer delete(stack)
		append(&stack, v.node_id)
		for len(stack) > 0 {
			cur_id := pop(&stack)
			n, ok := s.nodes[cur_id]
			if !ok { continue }
			for cid in n.child_ids {
				append(&stack, cid)
			}
			delete_key(&s.nodes, cur_id)
			append(&removed, n)
			append(&out.removed_ids, cur_id)
			if f_id, hf := s.focused_node_id.?; hf && f_id == cur_id {
				s.focused_node_id = nil
				out.focus_changed = true
				out.new_focus_id = nil
			}
		}
		append(undo, Undo_Entry{
			kind          = .Remove_Subtree,
			node_id       = v.node_id,
			parent_id     = parent_id,
			insert_index  = idx_in_parent,
			old_root      = old_root,
			old_focus     = old_focus,
			removed_nodes = removed,
		})

	case Render_Op_Set_Attribute:
		node, ok := s.nodes[v.node_id]
		if !ok { return .None }
		old_val, had_old := node.attributes[v.name]
		old_is: Maybe(string)
		if cur_is, has_is := node.inline_style.?; has_is {
			old_is = strings.clone(cur_is, s.allocator)
		}
		u := Undo_Entry{
			kind             = .Set_Attribute,
			node_id          = v.node_id,
			attr_name        = strings.clone(v.name, s.allocator),
			had_old_attr     = had_old,
			old_attr_value   = strings.clone(old_val, s.allocator) if had_old else "",
			old_inline_style = old_is,
		}
		if had_old {
			delete(old_val, s.allocator)
			node.attributes[v.name] = strings.clone(v.value, s.allocator)
		} else {
			node.attributes[strings.clone(v.name, s.allocator)] = strings.clone(v.value, s.allocator)
		}
		if v.name == "style" {
			if cur_is, has_is := node.inline_style.?; has_is { delete(cur_is, s.allocator) }
			node.inline_style = strings.clone(v.value, s.allocator)
		}
		append(&out.mutated_ids, v.node_id)
		append(undo, u)

	case Render_Op_Remove_Attribute:
		node, ok := s.nodes[v.node_id]
		if !ok { return .None }
		if !(v.name in node.attributes) { return .None }
		old_k, old_v := delete_key(&node.attributes, v.name)
		old_is: Maybe(string)
		if cur_is, has_is := node.inline_style.?; has_is {
			old_is = strings.clone(cur_is, s.allocator)
		}
		if v.name == "style" {
			if cur_is, has_is := node.inline_style.?; has_is { delete(cur_is, s.allocator) }
			node.inline_style = nil
		}
		delete(old_k, s.allocator)
		append(&out.mutated_ids, v.node_id)
		append(undo, Undo_Entry{
			kind             = .Set_Attribute,
			node_id          = v.node_id,
			attr_name        = strings.clone(v.name, s.allocator),
			had_old_attr     = true,
			old_attr_value   = old_v,
			old_inline_style = old_is,
		})

	case Render_Op_Set_Text:
		node, ok := s.nodes[v.node_id]
		if !ok { return .None }
		old_txt := node.text
		node.text = strings.clone(v.text, s.allocator)
		append(&out.mutated_ids, v.node_id)
		append(undo, Undo_Entry{
			kind     = .Set_Text,
			node_id  = v.node_id,
			old_text = old_txt,
		})

	case Render_Op_Set_Control_State:
		node, ok := s.nodes[v.node_id]
		if !ok { return .None }
		old_cs := node.control_state
		old_has := node.has_control_state
		old_ack := node.acknowledged_edit_revision
		old_draft, had_draft := s.text_drafts[v.node_id]
		old_draft_copy := Text_Draft_State{}
		if had_draft {
			old_draft_copy = Text_Draft_State{
				text                = strings.clone(old_draft.text, s.allocator),
				selection_start     = old_draft.selection_start,
				selection_end       = old_draft.selection_end,
				ime_composing       = old_draft.ime_composing,
				ime_preedit         = strings.clone(old_draft.ime_preedit, s.allocator),
				local_edit_revision = old_draft.local_edit_revision,
			}
		}
		node.control_state = control_state_clone(v.state, s.allocator)
		node.has_control_state = control_state_tag(v.state) != 0
		node.acknowledged_edit_revision = v.acknowledged_edit_revision
		reconcile_text_draft(s, v.node_id, v.state, v.acknowledged_edit_revision)
		append(&out.mutated_ids, v.node_id)
		append(undo, Undo_Entry{
			kind              = .Set_Control_State,
			node_id           = v.node_id,
			old_control_state = old_cs,
			old_has_cs        = old_has,
			old_ack_rev       = old_ack,
			old_draft_existed = had_draft,
			old_draft         = old_draft_copy,
		})

	case Render_Op_Set_Focus:
		old_focus := s.focused_node_id
		s.focused_node_id = v.node_id
		out.focus_changed = true
		out.new_focus_id = v.node_id
		append(undo, Undo_Entry{
			kind      = .Set_Focus,
			old_focus = old_focus,
		})

	case Render_Op_Set_Interaction_States:
		node, ok := s.nodes[v.node_id]
		if !ok { return .None }
		old_st := node.interaction_states
		node.interaction_states = v.states
		append(&out.mutated_ids, v.node_id)
		append(undo, Undo_Entry{
			kind             = .Set_Interaction_States,
			node_id          = v.node_id,
			old_interactions = old_st,
		})

	case Render_Op_Scroll_To:
		append(&out.scroll_commands, Scroll_Command{
			kind     = .Scroll_To,
			node_id  = v.node_id,
			x        = v.x,
			y        = v.y,
			animated = v.animated,
		})

	case Render_Op_Scroll_Into_View:
		append(&out.scroll_commands, Scroll_Command{
			kind     = .Scroll_Into_View,
			node_id  = v.node_id,
			anchor   = v.anchor,
			animated = v.animated,
		})

	case Render_Op_Set_Resolved_Styles:
		node, ok := s.nodes[v.node_id]
		if !ok { return .None }
		old_styles := node.resolved_styles
		node.resolved_styles = clone_string_slice(v.statements, s.allocator) if v.has_statements else nil
		append(&out.mutated_ids, v.node_id)
		append(undo, Undo_Entry{
			kind       = .Set_Resolved_Styles,
			node_id    = v.node_id,
			old_styles = old_styles,
		})

	case Render_Op_Set_Interned_Styles:
		node, ok := s.nodes[v.node_id]
		if !ok { return .None }
		for idx in v.indices {
			if int(idx) >= len(style_table) {
				return .Style_Index_Out_Of_Bounds
			}
		}
		old_styles := node.resolved_styles
		new_styles: []string
		if len(v.indices) > 0 {
			new_styles = make([]string, len(v.indices), s.allocator)
			for idx, i in v.indices {
				new_styles[i] = strings.clone(style_table[idx], s.allocator)
			}
		}
		node.resolved_styles = new_styles
		append(&out.mutated_ids, v.node_id)
		append(undo, Undo_Entry{
			kind       = .Set_Resolved_Styles,
			node_id    = v.node_id,
			old_styles = old_styles,
		})
	}
	return .None
}

@(private = "file")
cleanup_undo_entry_committed :: proc(u: ^Undo_Entry, allocator := context.allocator) {
	switch u.kind {
	case .Replace_All:
		for _, n in u.old_nodes_map {
			fyre_node_destroy(n, allocator)
			free(n, allocator)
		}
		delete(u.old_nodes_map)
	case .Insert_Subtree:
		delete(u.inserted_ids)
	case .Remove_Subtree:
		for n in u.removed_nodes {
			fyre_node_destroy(n, allocator)
			free(n, allocator)
		}
		delete(u.removed_nodes)
	case .Set_Attribute:
		delete(u.attr_name, allocator)
		delete(u.old_attr_value, allocator)
		if is, ok := u.old_inline_style.?; ok { delete(is, allocator) }
	case .Set_Text:
		delete(u.old_text, allocator)
	case .Set_Control_State:
		control_state_destroy(&u.old_control_state, allocator)
		if u.old_draft_existed {
			text_draft_destroy(&u.old_draft, allocator)
		}
	case .Set_Focus, .Set_Interaction_States:
	case .Set_Resolved_Styles:
		free_string_slice(u.old_styles, allocator)
	}
}

@(private = "file")
rollback_undo_log :: proc(s: ^Fyre_Node_Store, undo: ^[dynamic]Undo_Entry) {
	for i := len(undo^) - 1; i >= 0; i -= 1 {
		u := &undo^[i]
		switch u.kind {
		case .Replace_All:
			for _, n in s.nodes {
				fyre_node_destroy(n, s.allocator)
				free(n, s.allocator)
			}
			delete(s.nodes)
			s.nodes = u.old_nodes_map
			s.root_id = u.old_root
			s.focused_node_id = u.old_focus
		case .Insert_Subtree:
			if pid, hp := u.parent_id.?; hp {
				if pnode, pok := s.nodes[pid]; pok && u.insert_index >= 0 && u.insert_index < len(pnode.child_ids) {
					ordered_remove(&pnode.child_ids, u.insert_index)
				}
			}
			for id in u.inserted_ids {
				if n, ok := s.nodes[id]; ok {
					delete_key(&s.nodes, id)
					fyre_node_destroy(n, s.allocator)
					free(n, s.allocator)
				}
			}
			delete(u.inserted_ids)
		case .Remove_Subtree:
			for n in u.removed_nodes {
				s.nodes[n.id] = n
			}
			delete(u.removed_nodes)
			if pid, hp := u.parent_id.?; hp && u.insert_index >= 0 {
				if pnode, pok := s.nodes[pid]; pok {
					inject_at(&pnode.child_ids, min(u.insert_index, len(pnode.child_ids)), u.node_id)
				}
			}
			s.root_id = u.old_root
			s.focused_node_id = u.old_focus
		case .Set_Attribute:
			if n, ok := s.nodes[u.node_id]; ok {
				if u.had_old_attr {
					if cur_v, exists := n.attributes[u.attr_name]; exists {
						delete(cur_v, s.allocator)
						n.attributes[u.attr_name] = u.old_attr_value
					} else {
						n.attributes[strings.clone(u.attr_name, s.allocator)] = u.old_attr_value
					}
				} else {
					if u.attr_name in n.attributes {
						k, v := delete_key(&n.attributes, u.attr_name)
						delete(k, s.allocator)
						delete(v, s.allocator)
					}
					delete(u.old_attr_value, s.allocator)
				}
				if cur_is, has_is := n.inline_style.?; has_is { delete(cur_is, s.allocator) }
				n.inline_style = u.old_inline_style
			} else {
				delete(u.old_attr_value, s.allocator)
				if is, has_is := u.old_inline_style.?; has_is { delete(is, s.allocator) }
			}
			delete(u.attr_name, s.allocator)
		case .Set_Text:
			if n, ok := s.nodes[u.node_id]; ok {
				delete(n.text, s.allocator)
				n.text = u.old_text
			} else {
				delete(u.old_text, s.allocator)
			}
		case .Set_Control_State:
			if n, ok := s.nodes[u.node_id]; ok {
				control_state_destroy(&n.control_state, s.allocator)
				n.control_state = u.old_control_state
				n.has_control_state = u.old_has_cs
				n.acknowledged_edit_revision = u.old_ack_rev
			} else {
				control_state_destroy(&u.old_control_state, s.allocator)
			}
			if cur_d, had := s.text_drafts[u.node_id]; had {
				text_draft_destroy(&cur_d, s.allocator)
				delete_key(&s.text_drafts, u.node_id)
			}
			if u.old_draft_existed {
				s.text_drafts[u.node_id] = u.old_draft
			}
		case .Set_Focus:
			s.focused_node_id = u.old_focus
		case .Set_Interaction_States:
			if n, ok := s.nodes[u.node_id]; ok {
				n.interaction_states = u.old_interactions
			}
		case .Set_Resolved_Styles:
			if n, ok := s.nodes[u.node_id]; ok {
				free_string_slice(n.resolved_styles, s.allocator)
				n.resolved_styles = u.old_styles
			} else {
				free_string_slice(u.old_styles, s.allocator)
			}
		}
	}
}
