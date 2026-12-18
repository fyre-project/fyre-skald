package fyre_skald

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:time"
import bridge "fyre:bridge"

DIAG_DEDUP_RING_CAPACITY :: 1024

Diagnostic_Event :: struct {
	id:           u64,
	timestamp_ns: i64,
	severity:     bridge.Diagnostic_Severity,
	category:     string,
	code:         string,
	node_summary: string,
	message:      string,
	hint:         string,
}

Diagnostic_Observer :: #type proc(user: rawptr, ev: Diagnostic_Event)

@(private = "file")
Observer_Entry :: struct {
	token: u64,
	cb:    Diagnostic_Observer,
	user:  rawptr,
}

// Thread-safe `Diagnostics_Hub` with 1,024-key FIFO deduplication ring (`SPEC.md` §11.2).
Diagnostics_Hub :: struct {
	allocator:        runtime.Allocator,
	mutex:            sync.Mutex,
	minimum_severity: bridge.Diagnostic_Severity,
	mirror_to_stderr: bool,
	next_id:          u64,
	next_token:       u64,
	dedup_set:        map[string]struct{},
	dedup_ring:       [dynamic]string,
	events:           [dynamic]Diagnostic_Event,
	observers:        [dynamic]Observer_Entry,
}

diagnostics_hub_init :: proc(h: ^Diagnostics_Hub, allocator := context.allocator) {
	min_sev := bridge.Diagnostic_Severity.Warning when ODIN_DEBUG else bridge.Diagnostic_Severity.Error
	mirror  := true when ODIN_DEBUG else false
	h^ = Diagnostics_Hub{
		allocator        = allocator,
		minimum_severity = min_sev,
		mirror_to_stderr = mirror,
		next_id          = 1,
		next_token       = 1,
		dedup_set        = make(map[string]struct{}, 128, allocator),
		dedup_ring       = make([dynamic]string, 0, 128, allocator),
		events           = make([dynamic]Diagnostic_Event, 0, 64, allocator),
		observers        = make([dynamic]Observer_Entry, 0, 4, allocator),
	}
}

diagnostics_hub_destroy :: proc(h: ^Diagnostics_Hub) {
	sync.mutex_lock(&h.mutex)
	defer sync.mutex_unlock(&h.mutex)
	for s in h.dedup_ring {
		delete(s, h.allocator)
	}
	delete(h.dedup_ring)
	delete(h.dedup_set)
	for &ev in h.events {
		free_diagnostic_event(&ev, h.allocator)
	}
	delete(h.events)
	delete(h.observers)
}

@(private = "file")
free_diagnostic_event :: proc(ev: ^Diagnostic_Event, allocator: runtime.Allocator) {
	delete(ev.category, allocator)
	delete(ev.code, allocator)
	delete(ev.node_summary, allocator)
	delete(ev.message, allocator)
	delete(ev.hint, allocator)
}

diagnostics_reset_deduplication :: proc(h: ^Diagnostics_Hub) {
	sync.mutex_lock(&h.mutex)
	defer sync.mutex_unlock(&h.mutex)
	for s in h.dedup_ring {
		delete(s, h.allocator)
	}
	clear(&h.dedup_ring)
	clear(&h.dedup_set)
}

diagnostics_clear_events :: proc(h: ^Diagnostics_Hub) {
	sync.mutex_lock(&h.mutex)
	defer sync.mutex_unlock(&h.mutex)
	for &ev in h.events {
		free_diagnostic_event(&ev, h.allocator)
	}
	clear(&h.events)
	for s in h.dedup_ring {
		delete(s, h.allocator)
	}
	clear(&h.dedup_ring)
	clear(&h.dedup_set)
}

diagnostics_add_observer :: proc(h: ^Diagnostics_Hub, cb: Diagnostic_Observer, user: rawptr) -> u64 {
	sync.mutex_lock(&h.mutex)
	defer sync.mutex_unlock(&h.mutex)
	tok := h.next_token
	h.next_token += 1
	append(&h.observers, Observer_Entry{token = tok, cb = cb, user = user})
	return tok
}

diagnostics_remove_observer :: proc(h: ^Diagnostics_Hub, token: u64) {
	sync.mutex_lock(&h.mutex)
	defer sync.mutex_unlock(&h.mutex)
	for obs, i in h.observers {
		if obs.token == token {
			ordered_remove(&h.observers, i)
			return
		}
	}
}

diagnostics_emit :: proc(
	h: ^Diagnostics_Hub,
	code: string,
	severity: bridge.Diagnostic_Severity,
	category: string,
	message: string,
	node_summary := "",
	hint := "",
) -> bool {
	if h == nil { return false }

	sync.mutex_lock(&h.mutex)
	key := fmt.aprintf("%s|%s|%s", code, node_summary, message, allocator = h.allocator)
	if key in h.dedup_set {
		delete(key, h.allocator)
		sync.mutex_unlock(&h.mutex)
		return false
	}
	if len(h.dedup_ring) >= DIAG_DEDUP_RING_CAPACITY {
		oldest := h.dedup_ring[0]
		ordered_remove(&h.dedup_ring, 0)
		delete_key(&h.dedup_set, oldest)
		delete(oldest, h.allocator)
	}
	h.dedup_set[key] = {}
	append(&h.dedup_ring, key)

	ev := Diagnostic_Event{
		id           = h.next_id,
		timestamp_ns = time.now()._nsec,
		severity     = severity,
		category     = strings.clone(category, h.allocator),
		code         = strings.clone(code, h.allocator),
		node_summary = strings.clone(node_summary, h.allocator),
		message      = strings.clone(message, h.allocator),
		hint         = strings.clone(hint, h.allocator),
	}
	h.next_id += 1
	append(&h.events, ev)

	// Cap retained recent log at 512 events to stay memory-bounded
	if len(h.events) > 512 {
		free_diagnostic_event(&h.events[0], h.allocator)
		ordered_remove(&h.events, 0)
	}

	should_mirror := h.mirror_to_stderr && u8(severity) >= u8(h.minimum_severity)
	obs_copy := make([]Observer_Entry, len(h.observers), context.temp_allocator)
	copy(obs_copy, h.observers[:])
	sync.mutex_unlock(&h.mutex)

	if should_mirror {
		sev_str := "INFO"
		switch severity {
		case .Info:    sev_str = "INFO"
		case .Warning: sev_str = "WARNING"
		case .Error:   sev_str = "ERROR"
		}
		if len(node_summary) > 0 {
			fmt.eprintfln("[Fyre %s][%s][%s] %s: %s", sev_str, code, category, node_summary, message)
		} else {
			fmt.eprintfln("[Fyre %s][%s][%s]: %s", sev_str, code, category, message)
		}
	}

	for o in obs_copy {
		if o.cb != nil {
			o.cb(o.user, ev)
		}
	}
	return true
}

diagnostics_count :: proc(h: ^Diagnostics_Hub) -> int {
	if h == nil { return 0 }
	sync.mutex_lock(&h.mutex)
	defer sync.mutex_unlock(&h.mutex)
	return len(h.events)
}

diagnostics_count_code :: proc(h: ^Diagnostics_Hub, code: string) -> int {
	if h == nil { return 0 }
	sync.mutex_lock(&h.mutex)
	defer sync.mutex_unlock(&h.mutex)
	n := 0
	for ev in h.events {
		if ev.code == code { n += 1 }
	}
	return n
}

diagnostics_snapshot :: proc(h: ^Diagnostics_Hub, allocator := context.allocator) -> []Diagnostic_Event {
	if h == nil { return nil }
	sync.mutex_lock(&h.mutex)
	defer sync.mutex_unlock(&h.mutex)
	if len(h.events) == 0 { return nil }
	out := make([]Diagnostic_Event, len(h.events), allocator)
	for ev, i in h.events {
		out[i] = Diagnostic_Event{
			id           = ev.id,
			timestamp_ns = ev.timestamp_ns,
			severity     = ev.severity,
			category     = strings.clone(ev.category, allocator),
			code         = strings.clone(ev.code, allocator),
			node_summary = strings.clone(ev.node_summary, allocator),
			message      = strings.clone(ev.message, allocator),
			hint         = strings.clone(ev.hint, allocator),
		}
	}
	return out
}

diagnostics_snapshot_destroy :: proc(events: []Diagnostic_Event, allocator := context.allocator) {
	for &ev in events {
		free_diagnostic_event(&ev, allocator)
	}
	delete(events, allocator)
}
