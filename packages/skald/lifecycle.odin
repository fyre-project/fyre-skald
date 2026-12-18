package fyre_skald

import "base:runtime"
import "core:crypto/hash"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:thread"
import bridge "fyre:bridge"

LIFECYCLE_CACHE_SCHEMA_VERSION :: u32(1)
LIFECYCLE_MAX_ORIGIN_BYTES     :: 128 * 1024 // 128 KiB per origin
LIFECYCLE_MAX_ORIGINS_LRU      :: 32

Lifecycle_Tier :: enum {
	Tier1_Live_Memory,
	Tier2_Disk_Cache,
	Tier3_Bundled,
	Tier4_BuiltIn,
}

Lifecycle_Template_Record :: struct {
	kind:         bridge.Lifecycle_Kind,
	presentation: bridge.Lifecycle_Presentation,
	vml:          string,
}

Origin_Template_Set :: struct {
	origin:    string,
	templates: map[bridge.Lifecycle_Kind]Lifecycle_Template_Record,
}

// 4-Tier Canonical-Origin `<head>` Lifecycle Manager (`SPEC.md` §9.3):
// - Tier 1: Live in-memory templates strictly keyed by canonical origin (`scheme://host[:port]`)
// - Tier 2: Async off-UI SHA-256 disk JSON cache (`schemaVersion=1`, `<=128 KiB/origin`, `<=32` origins LRU,
//           emits `FYRE-LIFECYCLE-001` on corrupt/oversized/schema mismatch)
// - Tier 3: App-bundled VML templates
// - Tier 4: Built-in declarative VML templates
// ALL tiers parse & render through the real VML/VSS renderer — NEVER hardcoded fallback cards!
Lifecycle_Manager :: struct {
	allocator:      runtime.Allocator,
	mutex:          sync.Mutex,
	cache_dir:      string,
	tier1_origins:  map[string]Origin_Template_Set,
	tier2_lru:      [dynamic]string,
	tier3_bundled:  map[bridge.Lifecycle_Kind]Lifecycle_Template_Record,
	tier4_builtin:  map[bridge.Lifecycle_Kind]Lifecycle_Template_Record,
	active_state:   bridge.Connection_State,
	active_origin:  string,
	pending_writes: [dynamic]^thread.Thread,
}

lifecycle_manager_init :: proc(m: ^Lifecycle_Manager, cache_dir := "", allocator := context.allocator) {
	m^ = Lifecycle_Manager{
		allocator      = allocator,
		cache_dir      = strings.clone(cache_dir, allocator),
		tier1_origins  = make(map[string]Origin_Template_Set, 8, allocator),
		tier2_lru      = make([dynamic]string, 0, LIFECYCLE_MAX_ORIGINS_LRU, allocator),
		tier3_bundled  = make(map[bridge.Lifecycle_Kind]Lifecycle_Template_Record, 4, allocator),
		tier4_builtin  = make(map[bridge.Lifecycle_Kind]Lifecycle_Template_Record, 4, allocator),
		active_state   = bridge.Connection_State{tag = .Connected},
		active_origin  = strings.clone("https://fyre.local", allocator),
		pending_writes = make([dynamic]^thread.Thread, 0, 4, allocator),
	}
	seed_builtin_lifecycle_vml(m)
}

lifecycle_manager_destroy :: proc(m: ^Lifecycle_Manager) {
	// Wait for any in-flight Tier-2 async disk cache writes to complete cleanly before teardown.
	lifecycle_manager_flush(m)

	sync.mutex_lock(&m.mutex)
	defer sync.mutex_unlock(&m.mutex)
	for orig, &set in m.tier1_origins {
		delete(orig, m.allocator)
		delete(set.origin, m.allocator)
		for _, rec in set.templates { delete(rec.vml, m.allocator) }
		delete(set.templates)
	}
	delete(m.tier1_origins)
	for o in m.tier2_lru { delete(o, m.allocator) }
	delete(m.tier2_lru)
	for _, rec in m.tier3_bundled { delete(rec.vml, m.allocator) }
	delete(m.tier3_bundled)
	for _, rec in m.tier4_builtin { delete(rec.vml, m.allocator) }
	delete(m.tier4_builtin)
	bridge.connection_state_destroy(&m.active_state, m.allocator)
	delete(m.active_origin, m.allocator)
	delete(m.cache_dir, m.allocator)
	delete(m.pending_writes)
}

lifecycle_manager_flush :: proc(m: ^Lifecycle_Manager) {
	sync.mutex_lock(&m.mutex)
	threads := make([]^thread.Thread, len(m.pending_writes), context.temp_allocator)
	copy(threads, m.pending_writes[:])
	clear(&m.pending_writes)
	sync.mutex_unlock(&m.mutex)

	for th in threads {
		if th != nil {
			thread.join(th)
			thread.destroy(th)
		}
	}
}

lifecycle_manager_set_bundled :: proc(m: ^Lifecycle_Manager, kind: bridge.Lifecycle_Kind, pres: bridge.Lifecycle_Presentation, vml: string) {
	sync.mutex_lock(&m.mutex)
	defer sync.mutex_unlock(&m.mutex)
	if prev, ok := m.tier3_bundled[kind]; ok {
		delete(prev.vml, m.allocator)
	}
	m.tier3_bundled[kind] = Lifecycle_Template_Record{
		kind         = kind,
		presentation = pres,
		vml          = strings.clone(vml, m.allocator),
	}
}

lifecycle_manager_set_connection_state :: proc(m: ^Lifecycle_Manager, state: bridge.Connection_State, origin_url := "") {
	sync.mutex_lock(&m.mutex)
	defer sync.mutex_unlock(&m.mutex)
	bridge.connection_state_destroy(&m.active_state, m.allocator)
	cloned := bridge.Connection_State{tag = state.tag}
	if r, ok := state.reason.?; ok {
		cloned.reason = strings.clone(r, m.allocator)
	}
	if f, ok := state.failure.?; ok {
		cloned.failure = bridge.Navigation_Failure{
			tab_id      = f.tab_id,
			url         = strings.clone(f.url, m.allocator),
			message     = strings.clone(f.message, m.allocator),
			status_code = f.status_code,
			is_offline  = f.is_offline,
		}
	}
	m.active_state = cloned
	if len(origin_url) > 0 {
		delete(m.active_origin, m.allocator)
		m.active_origin = bridge.canonical_origin(origin_url, m.allocator)
	}
}

// Ingest `<head>` lifecycle templates parsed from a VML document for `raw_url`'s canonical origin.
// Stores in Tier 1 (per-origin memory) and schedules async off-UI Tier-2 SHA-256 disk write.
lifecycle_manager_ingest_from_vml :: proc(m: ^Lifecycle_Manager, raw_url: string, vml: string, diag: ^Diagnostics_Hub = nil) -> int {
	next_id: bridge.Node_ID = 1
	env, err_msg, ok := bridge.vml_parse_envelope(vml, &next_id, m.allocator)
	defer delete(err_msg, m.allocator)
	if !ok { return 0 }
	defer bridge.envelope_result_destroy(&env, m.allocator)

	origin := bridge.canonical_origin(raw_url, m.allocator)
	defer delete(origin, m.allocator)

	if len(env.lifecycle_templates) == 0 {
		return 0
	}

	sync.mutex_lock(&m.mutex)
	set, has_set := m.tier1_origins[origin]
	if !has_set {
		set = Origin_Template_Set{
			origin    = strings.clone(origin, m.allocator),
			templates = make(map[bridge.Lifecycle_Kind]Lifecycle_Template_Record, 4, m.allocator),
		}
	}

	ingested := 0
	for &tmpl in env.lifecycle_templates {
		ser, sok := bridge.vml_serialize(&tmpl.node, m.allocator)
		if !sok { continue }
		if prev, had := set.templates[tmpl.kind]; had {
			delete(prev.vml, m.allocator)
		}
		set.templates[tmpl.kind] = Lifecycle_Template_Record{
			kind         = tmpl.kind,
			presentation = tmpl.presentation,
			vml          = ser,
		}
		ingested += 1
	}

	if has_set {
		m.tier1_origins[origin] = set
	} else {
		m.tier1_origins[strings.clone(origin, m.allocator)] = set
	}

	// Prepare Tier-2 async JSON payload while locked, then write off-UI-thread!
	cache_dir := strings.clone(m.cache_dir, m.allocator)
	json_payload := ""
	if len(cache_dir) > 0 && ingested > 0 {
		json_payload = encode_origin_cache_json(origin, &set, m.allocator)
		touch_tier2_lru_locked(m, origin)
	}
	sync.mutex_unlock(&m.mutex)

	if len(cache_dir) > 0 && len(json_payload) > 0 {
		if len(json_payload) > LIFECYCLE_MAX_ORIGIN_BYTES {
			if diag != nil {
				diagnostics_emit(diag, bridge.DIAG_LIFECYCLE_CACHE, .Warning, "network",
					fmt.tprintf("Tier-2 lifecycle cache for '%s' exceeded 128 KiB cap; skipped disk write.", origin))
			}
			delete(json_payload, m.allocator)
			delete(cache_dir, m.allocator)
		} else {
			schedule_tier2_disk_write(m, cache_dir, origin, json_payload)
		}
	} else {
		delete(cache_dir, m.allocator)
		delete(json_payload, m.allocator)
	}
	return ingested
}

// Resolve the winning lifecycle template VML for `(origin_url, kind)` across Tiers 1 -> 2 -> 3 -> 4.
// Strictly isolated by canonical origin (`scheme://host[:port]`) — NEVER bleeds across origins!
lifecycle_manager_resolve :: proc(
	m: ^Lifecycle_Manager,
	origin_url: string,
	kind: bridge.Lifecycle_Kind,
	diag: ^Diagnostics_Hub = nil,
	allocator := context.allocator,
) -> (rec: Lifecycle_Template_Record, tier: Lifecycle_Tier, ok: bool) {
	origin := bridge.canonical_origin(origin_url, context.temp_allocator)

	sync.mutex_lock(&m.mutex)
	// Tier 1: live per-origin memory
	if set, has_orig := m.tier1_origins[origin]; has_orig {
		if found, has_kind := set.templates[kind]; has_kind {
			rec = Lifecycle_Template_Record{
				kind         = found.kind,
				presentation = found.presentation,
				vml          = strings.clone(found.vml, allocator),
			}
			sync.mutex_unlock(&m.mutex)
			return rec, .Tier1_Live_Memory, true
		}
	}
	cache_dir := strings.clone(m.cache_dir, context.temp_allocator)
	sync.mutex_unlock(&m.mutex)

	// Tier 2: per-origin SHA-256 disk JSON cache (outside mutex)
	if len(cache_dir) > 0 {
		if t2_rec, t2_ok := read_tier2_origin_cache(cache_dir, origin, kind, diag, allocator); t2_ok {
			return t2_rec, .Tier2_Disk_Cache, true
		}
	}

	sync.mutex_lock(&m.mutex)
	defer sync.mutex_unlock(&m.mutex)
	// Tier 3: app-bundled templates
	if found, has_t3 := m.tier3_bundled[kind]; has_t3 {
		return Lifecycle_Template_Record{
			kind         = found.kind,
			presentation = found.presentation,
			vml          = strings.clone(found.vml, allocator),
		}, .Tier3_Bundled, true
	}
	// Tier 4: built-in declarative VML templates
	if found, has_t4 := m.tier4_builtin[kind]; has_t4 {
		return Lifecycle_Template_Record{
			kind         = found.kind,
			presentation = found.presentation,
			vml          = strings.clone(found.vml, allocator),
		}, .Tier4_BuiltIn, true
	}
	return {}, .Tier4_BuiltIn, false
}

// Compute deterministic SHA-256 hex filename for a canonical origin (`SPEC.md` §9.3).
lifecycle_origin_cache_path :: proc(cache_dir: string, origin: string, allocator := context.temp_allocator) -> string {
	digest := hash.hash_string(.SHA256, origin, context.temp_allocator)
	hex := strings.builder_make(0, 64, context.temp_allocator)
	for b in digest {
		fmt.sbprintf(&hex, "%02x", b)
	}
	fname := fmt.tprintf("%s.json", strings.to_string(hex))
	joined, _ := filepath.join({cache_dir, fname}, allocator)
	return joined
}

@(private = "file")
touch_tier2_lru_locked :: proc(m: ^Lifecycle_Manager, origin: string) {
	for existing, i in m.tier2_lru {
		if existing == origin {
			delete(existing, m.allocator)
			ordered_remove(&m.tier2_lru, i)
			break
		}
	}
	append(&m.tier2_lru, strings.clone(origin, m.allocator))
	for len(m.tier2_lru) > LIFECYCLE_MAX_ORIGINS_LRU {
		evicted := m.tier2_lru[0]
		ordered_remove(&m.tier2_lru, 0)
		if len(m.cache_dir) > 0 {
			p := lifecycle_origin_cache_path(m.cache_dir, evicted, context.temp_allocator)
			_ = os.remove(p)
		}
		delete(evicted, m.allocator)
	}
}

@(private = "file")
encode_origin_cache_json :: proc(origin: string, set: ^Origin_Template_Set, allocator: runtime.Allocator) -> string {
	b := strings.builder_make(0, 512, allocator)
	strings.write_string(&b, `{"schemaVersion":`)
	fmt.sbprintf(&b, "%d", LIFECYCLE_CACHE_SCHEMA_VERSION)
	strings.write_string(&b, `,"origin":`)
	bridge.write_json_escaped_string(&b, origin)
	strings.write_string(&b, `,"templates":{`)
	first := true
	for k, rec in set.templates {
		if !first { strings.write_byte(&b, ',') }
		first = false
		bridge.write_json_escaped_string(&b, lifecycle_kind_name(k))
		strings.write_string(&b, `:{"presentation":`)
		fmt.sbprintf(&b, "%d", u8(rec.presentation))
		strings.write_string(&b, `,"vml":`)
		bridge.write_json_escaped_string(&b, rec.vml)
		strings.write_byte(&b, '}')
	}
	strings.write_string(&b, `}}`)
	return strings.to_string(b)
}

@(private = "file")
Tier2_Write_Job :: struct {
	allocator:    runtime.Allocator,
	cache_dir:    string,
	origin:       string,
	json_payload: string,
}

@(private = "file")
schedule_tier2_disk_write :: proc(m: ^Lifecycle_Manager, cache_dir: string, origin: string, json_payload: string) {
	job := new(Tier2_Write_Job, m.allocator)
	job^ = Tier2_Write_Job{
		allocator    = m.allocator,
		cache_dir    = cache_dir,
		origin       = strings.clone(origin, m.allocator),
		json_payload = json_payload,
	}
	worker :: proc(t: ^thread.Thread) {
		j := (^Tier2_Write_Job)(t.data)
		alloc := j.allocator
		_ = os.make_directory_all(j.cache_dir)
		path := lifecycle_origin_cache_path(j.cache_dir, j.origin, alloc)
		_ = os.write_entire_file(path, transmute([]u8)j.json_payload)
		delete(path, alloc)
		delete(j.cache_dir, alloc)
		delete(j.origin, alloc)
		delete(j.json_payload, alloc)
		free(j, alloc)
	}
	th := thread.create(worker)
	if th != nil {
		th.data = job
		thread.start(th)
		sync.mutex_lock(&m.mutex)
		append(&m.pending_writes, th)
		sync.mutex_unlock(&m.mutex)
	} else {
		delete(job.cache_dir, m.allocator)
		delete(job.origin, m.allocator)
		delete(job.json_payload, m.allocator)
		free(job, m.allocator)
	}
}

@(private = "file")
read_tier2_origin_cache :: proc(
	cache_dir: string,
	origin: string,
	kind: bridge.Lifecycle_Kind,
	diag: ^Diagnostics_Hub,
	allocator: runtime.Allocator,
) -> (Lifecycle_Template_Record, bool) {
	path := lifecycle_origin_cache_path(cache_dir, origin, context.temp_allocator)
	data, rerr := os.read_entire_file(path, context.temp_allocator)
	if rerr != nil { return {}, false }
	if len(data) > LIFECYCLE_MAX_ORIGIN_BYTES {
		if diag != nil {
			diagnostics_emit(diag, bridge.DIAG_LIFECYCLE_CACHE, .Warning, "network",
				fmt.tprintf("Tier-2 lifecycle cache file for '%s' exceeds 128 KiB; discarding.", origin))
		}
		_ = os.remove(path)
		return {}, false
	}

	parsed, perr := json.parse_string(string(data), .JSON, false, context.temp_allocator)
	if perr != .None {
		if diag != nil {
			diagnostics_emit(diag, bridge.DIAG_LIFECYCLE_CACHE, .Warning, "network",
				fmt.tprintf("Corrupt Tier-2 lifecycle cache JSON for '%s'; discarding and falling back.", origin))
		}
		_ = os.remove(path)
		return {}, false
	}
	obj, is_obj := parsed.(json.Object)
	if !is_obj {
		if diag != nil {
			diagnostics_emit(diag, bridge.DIAG_LIFECYCLE_CACHE, .Warning, "network",
				"Invalid Tier-2 lifecycle cache root; discarding.")
		}
		return {}, false
	}

	sv_ok := false
	if sv, has_sv := obj["schemaVersion"]; has_sv {
		switch v in sv {
		case json.Integer: sv_ok = u32(v) == LIFECYCLE_CACHE_SCHEMA_VERSION
		case json.Float:   sv_ok = u32(v) == LIFECYCLE_CACHE_SCHEMA_VERSION
		case json.Null, json.Boolean, json.String, json.Array, json.Object:
		}
	}
	if !sv_ok {
		if diag != nil {
			diagnostics_emit(diag, bridge.DIAG_LIFECYCLE_CACHE, .Warning, "network",
				"Tier-2 lifecycle cache schemaVersion mismatch; discarding.")
		}
		_ = os.remove(path)
		return {}, false
	}

	// Verify origin inside payload strictly matches requested origin (defense in depth!)
	if orig_val, has_o := obj["origin"]; has_o {
		if orig_str, is_s := orig_val.(json.String); !is_s || orig_str != origin {
			return {}, false
		}
	}

	tmpls_val, has_t := obj["templates"]
	if !has_t { return {}, false }
	tmpls_obj, is_tobj := tmpls_val.(json.Object)
	if !is_tobj { return {}, false }

	entry_val, has_k := tmpls_obj[lifecycle_kind_name(kind)]
	if !has_k { return {}, false }
	entry_obj, is_eobj := entry_val.(json.Object)
	if !is_eobj { return {}, false }

	vml_val, has_v := entry_obj["vml"]
	if !has_v { return {}, false }
	vml_str, is_vstr := vml_val.(json.String)
	if !is_vstr || len(vml_str) == 0 { return {}, false }

	pres := bridge.Lifecycle_Presentation.Overlay
	if p_val, has_p := entry_obj["presentation"]; has_p {
		switch v in p_val {
		case json.Integer: if v >= 0 && v <= 2 { pres = bridge.Lifecycle_Presentation(v) }
		case json.Float:   if v >= 0 && v <= 2 { pres = bridge.Lifecycle_Presentation(u8(v)) }
		case json.Null, json.Boolean, json.String, json.Array, json.Object:
		}
	}
	return Lifecycle_Template_Record{
		kind         = kind,
		presentation = pres,
		vml          = strings.clone(vml_str, allocator),
	}, true
}

lifecycle_kind_name :: proc(k: bridge.Lifecycle_Kind) -> string {
	switch k {
	case .Launch:       return "launch"
	case .Connecting:   return "connecting"
	case .Disconnected: return "disconnected"
	case .Error:        return "error"
	}
	return "error"
}

@(private = "file")
seed_builtin_lifecycle_vml :: proc(m: ^Lifecycle_Manager) {
	m.tier4_builtin[.Launch] = Lifecycle_Template_Record{
		kind         = .Launch,
		presentation = .Overlay,
		vml = strings.clone(
			`<Card title="Launching Fyre Session"><Col spacing="10"><Spinner size="24"/><Text>Initializing native Skald runtime and Crane bridge...</Text></Col></Card>`,
			m.allocator,
		),
	}
	m.tier4_builtin[.Connecting] = Lifecycle_Template_Record{
		kind         = .Connecting,
		presentation = .Overlay,
		vml = strings.clone(
			`<Card title="Connecting"><Col spacing="10"><Spinner size="24"/><Text>Connecting to server...</Text><Button action="retry" title="Retry Connection"/></Col></Card>`,
			m.allocator,
		),
	}
	m.tier4_builtin[.Disconnected] = Lifecycle_Template_Record{
		kind         = .Disconnected,
		presentation = .Overlay,
		vml = strings.clone(
			`<Card title="Connection Interrupted"><Col spacing="10"><Alert title="Disconnected" description="Live connection lost. Showing cached state." tone="warning"/><Row spacing="8"><Button action="retry" title="Reconnect"/><Button action="reload" title="Reload"/></Row></Col></Card>`,
			m.allocator,
		),
	}
	m.tier4_builtin[.Error] = Lifecycle_Template_Record{
		kind         = .Error,
		presentation = .Replace,
		vml = strings.clone(
			`<Card title="Unable to Load Page"><Col spacing="10"><Alert title="Navigation Error" tone="danger"/><Text context="errorMessage"/><Text context="statusCode"/><Text context="failedURL"/><Row spacing="8"><Button action="retry" title="Try Again"/><Button action="back" title="Go Back"/></Row></Col></Card>`,
			m.allocator,
		),
	}
}
