package fyre_skald

import "base:runtime"
import "core:fmt"
import "core:strings"
import bridge "fyre:bridge"

FROZEN_SNAPSHOT_LRU_CAP :: 16
MAX_HISTORY_DELTA       :: 1024

Modal_Kind :: enum {
	None,
	Sheet,
	Full_Screen_Cover,
}

Modal_Presentation :: struct {
	kind:         Modal_Kind,
	title:        string,
	url:          string,
	source_node:  bridge.Node_ID,
}

Frozen_Snapshot_Entry :: struct {
	entry_key: string,
	url:       string,
	root:      bridge.Subtree_Node,
}

// Navigation_Coordinator (`SPEC.md` §9):
// - History stack + ±1024 clamped goHistory
// - Distinct `sheet` vs `fullScreenCover` modal presentations (strictly unidirectional!)
// - 16-entry LRU frozen back-stack snapshots (`is_frozen_snapshot` -> `FYRE-EVT-002`)
// - FIFO `pending_dialogs` matched by `request_id`
// - Deep-link sanitization (`FYRE-NAV-003`) & 64 KiB `Restorable_Session_State`
Navigation_Coordinator :: struct {
	allocator:         runtime.Allocator,
	current_url:       string,
	current_title:     string,
	history_urls:      [dynamic]string,
	history_index:     int,
	active_modal:      Modal_Presentation,
	pending_dialogs:   [dynamic]bridge.Dialog_Request,
	frozen_snapshots:  [dynamic]Frozen_Snapshot_Entry,
	last_nav_error:    string,
	is_frozen_view:    bool,
}

nav_coordinator_init :: proc(n: ^Navigation_Coordinator, allocator := context.allocator) {
	n^ = Navigation_Coordinator{
		allocator        = allocator,
		history_urls     = make([dynamic]string, 0, 16, allocator),
		history_index    = -1,
		pending_dialogs  = make([dynamic]bridge.Dialog_Request, 0, 4, allocator),
		frozen_snapshots = make([dynamic]Frozen_Snapshot_Entry, 0, FROZEN_SNAPSHOT_LRU_CAP, allocator),
	}
}

nav_coordinator_destroy :: proc(n: ^Navigation_Coordinator) {
	delete(n.current_url, n.allocator)
	delete(n.current_title, n.allocator)
	for u in n.history_urls { delete(u, n.allocator) }
	delete(n.history_urls)
	delete(n.active_modal.title, n.allocator)
	delete(n.active_modal.url, n.allocator)
	for &d in n.pending_dialogs { bridge.dialog_request_destroy(&d, n.allocator) }
	delete(n.pending_dialogs)
	for &fs in n.frozen_snapshots {
		delete(fs.entry_key, n.allocator)
		delete(fs.url, n.allocator)
		bridge.subtree_node_destroy(&fs.root, n.allocator)
	}
	delete(n.frozen_snapshots)
	delete(n.last_nav_error, n.allocator)
}

nav_coordinator_can_go_back :: proc(n: ^Navigation_Coordinator) -> bool {
	return n.history_index > 0
}

nav_coordinator_can_go_forward :: proc(n: ^Navigation_Coordinator) -> bool {
	return n.history_index >= 0 && n.history_index + 1 < len(n.history_urls)
}

nav_coordinator_clamp_delta :: proc(delta: i64) -> i64 {
	return clamp(delta, i64(-MAX_HISTORY_DELTA), i64(MAX_HISTORY_DELTA))
}

nav_coordinator_on_navigation :: proc(n: ^Navigation_Coordinator, ev: bridge.Navigation_Event) {
	delete(n.current_url, n.allocator)
	n.current_url = strings.clone(ev.url, n.allocator)

	if title, has_title := ev.title.?; has_title {
		delete(n.current_title, n.allocator)
		n.current_title = strings.clone(title, n.allocator)
	}

	delete(n.last_nav_error, n.allocator)
	n.last_nav_error = ""

	switch ev.presentation_hint {
	case .Sheet:
		delete(n.active_modal.title, n.allocator)
		delete(n.active_modal.url, n.allocator)
		n.active_modal = Modal_Presentation{
			kind  = .Sheet,
			title = strings.clone(n.current_title, n.allocator),
			url   = strings.clone(ev.url, n.allocator),
		}
	case .Full_Screen_Cover:
		delete(n.active_modal.title, n.allocator)
		delete(n.active_modal.url, n.allocator)
		n.active_modal = Modal_Presentation{
			kind  = .Full_Screen_Cover,
			title = strings.clone(n.current_title, n.allocator),
			url   = strings.clone(ev.url, n.allocator),
		}
	case .Pop_To_Root:
		nav_coordinator_clear_modal(n)
		for len(n.history_urls) > 1 {
			last := pop(&n.history_urls)
			delete(last, n.allocator)
		}
		if len(n.history_urls) == 1 {
			n.history_index = 0
		}
	case .None, .Push, .Replace:
		nav_coordinator_clear_modal(n)
		idx := int(ev.entry_index)
		if idx >= 0 && idx < len(n.history_urls) {
			n.history_index = idx
			delete(n.history_urls[idx], n.allocator)
			n.history_urls[idx] = strings.clone(ev.url, n.allocator)
		} else {
			// Truncate forward stack if pushing from mid-history
			for len(n.history_urls) > n.history_index + 1 {
				last := pop(&n.history_urls)
				delete(last, n.allocator)
			}
			append(&n.history_urls, strings.clone(ev.url, n.allocator))
			n.history_index = len(n.history_urls) - 1
		}
	}
}

nav_coordinator_clear_modal :: proc(n: ^Navigation_Coordinator) {
	delete(n.active_modal.title, n.allocator)
	delete(n.active_modal.url, n.allocator)
	n.active_modal = {}
}

nav_coordinator_on_failure :: proc(n: ^Navigation_Coordinator, f: bridge.Navigation_Failure, diag: ^Diagnostics_Hub = nil) {
	delete(n.last_nav_error, n.allocator)
	n.last_nav_error = strings.clone(f.message, n.allocator)
	if diag != nil {
		diagnostics_emit(diag, bridge.DIAG_NAV_FAILURE, .Warning, "navigation",
			fmt.tprintf("Navigation failed for '%s': %s", f.url, f.message))
	}
}

// Deep-link URL validation (`SPEC.md` §4.4 & §9.2): rejects unsafe schemes/traversal with `FYRE-NAV-003`.
nav_coordinator_validate_deep_link :: proc(n: ^Navigation_Coordinator, raw_url: string, diag: ^Diagnostics_Hub = nil) -> (string, bool) {
	_ = n
	clean, err := bridge.sanitize_url(raw_url, .Deep_Link)
	if err != .None {
		if diag != nil {
			diagnostics_emit(diag, bridge.DIAG_NAV_FAILURE, .Warning, "navigation",
				fmt.tprintf("Rejected unsafe deep link '%s' (%v).", raw_url, err))
		}
		return "", false
	}
	return clean, true
}

// Store a frozen back-stack snapshot in the 16-entry LRU cache (`SPEC.md` §9.1).
nav_coordinator_cache_frozen_snapshot :: proc(n: ^Navigation_Coordinator, entry_key: string, url: string, root: ^bridge.Subtree_Node) {
	// Replace if already present
	for &existing, i in n.frozen_snapshots {
		if existing.entry_key == entry_key {
			delete(existing.entry_key, n.allocator)
			delete(existing.url, n.allocator)
			bridge.subtree_node_destroy(&existing.root, n.allocator)
			ordered_remove(&n.frozen_snapshots, i)
			break
		}
	}
	if len(n.frozen_snapshots) >= FROZEN_SNAPSHOT_LRU_CAP {
		oldest := &n.frozen_snapshots[0]
		delete(oldest.entry_key, n.allocator)
		delete(oldest.url, n.allocator)
		bridge.subtree_node_destroy(&oldest.root, n.allocator)
		ordered_remove(&n.frozen_snapshots, 0)
	}
	append(&n.frozen_snapshots, Frozen_Snapshot_Entry{
		entry_key = strings.clone(entry_key, n.allocator),
		url       = strings.clone(url, n.allocator),
		root      = bridge.subtree_node_clone(root, n.allocator),
	})
}

// FIFO dialog queue matched by `request_id` (`SPEC.md` §9.1).
nav_coordinator_enqueue_dialog :: proc(n: ^Navigation_Coordinator, req: bridge.Dialog_Request) {
	cloned := bridge.Dialog_Request{
		id           = req.id,
		tab_id       = req.tab_id,
		kind         = req.kind,
		message      = strings.clone(req.message, n.allocator),
		default_text = strings.clone(req.default_text, n.allocator),
	}
	append(&n.pending_dialogs, cloned)
}

nav_coordinator_front_dialog :: proc(n: ^Navigation_Coordinator) -> (^bridge.Dialog_Request, bool) {
	if len(n.pending_dialogs) == 0 { return nil, false }
	return &n.pending_dialogs[0], true
}

nav_coordinator_pop_dialog_by_id :: proc(n: ^Navigation_Coordinator, request_id: u64) -> bool {
	for &d, i in n.pending_dialogs {
		if d.id == request_id {
			bridge.dialog_request_destroy(&d, n.allocator)
			ordered_remove(&n.pending_dialogs, i)
			return true
		}
	}
	return false
}

// 64 KiB restorable session state save/restore (`SPEC.md` §9.2).
nav_coordinator_save_session_json :: proc(n: ^Navigation_Coordinator, allocator := context.allocator) -> (string, bool) {
	return bridge.encode_restorable_session_state(bridge.Restorable_Session_State{
		schema_version = bridge.RESTORABLE_SESSION_SCHEMA,
		current_url    = n.current_url,
		history_urls   = n.history_urls[:],
		history_index  = n.history_index,
	}, allocator)
}

nav_coordinator_restore_session_json :: proc(n: ^Navigation_Coordinator, raw_json: string, diag: ^Diagnostics_Hub = nil) -> bool {
	state, ok := bridge.decode_restorable_session_state(raw_json, n.allocator)
	if !ok {
		if diag != nil {
			diagnostics_emit(diag, bridge.DIAG_NAV_FAILURE, .Warning, "navigation",
				"Dropped corrupt or oversized (> 64 KiB) FyreRestorableSessionState payload.")
		}
		return false
	}
	defer bridge.restorable_session_state_destroy(&state, n.allocator)

	delete(n.current_url, n.allocator)
	n.current_url = strings.clone(state.current_url, n.allocator)
	for u in n.history_urls { delete(u, n.allocator) }
	clear(&n.history_urls)
	for u in state.history_urls {
		append(&n.history_urls, strings.clone(u, n.allocator))
	}
	n.history_index = clamp(state.history_index, -1, len(n.history_urls) - 1)
	return true
}
