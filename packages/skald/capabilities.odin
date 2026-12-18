package fyre_skald

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"
import bridge "fyre:bridge"
import "vendor:sdl3"

Capability_Handler_Fn :: #type proc(
	user: rawptr,
	method: string,
	payload_json: string,
	allocator: runtime.Allocator,
) -> string

Capability_Provider :: struct {
	id:   string,
	cb:   Capability_Handler_Fn,
	user: rawptr,
}

// Layer-2 privacy-safe Capability Registry (`SPEC.md` §8.1–§8.2):
// - Ships ONLY `fyre.clipboard`, `fyre.filePicker`, `fyre.share`, `fyre.haptics` by default.
// - Layer-3 opt-in privacy modules (`fyre.geolocation`, `fyre.motion`, `fyre.notifications`)
//   register dynamically ONLY when explicitly linked and registered by the host app.
// - Supports synchronous AND off-UI-thread async dispatch so hooks never stall UI frames.
Capability_Registry :: struct {
	allocator:      runtime.Allocator,
	mutex:          sync.Mutex,
	providers:      map[string]Capability_Provider,
	clipboard_buf:  string, // in-memory mirror / headless fallback when SDL video isn't initialized
	use_os_clip:    bool,   // true when live SDL3 window is active
	haptic_count:   u64,
	last_haptic:    string,
	last_shared:    string,
}

capability_registry_init :: proc(r: ^Capability_Registry, use_os_clipboard := false, allocator := context.allocator) {
	r^ = Capability_Registry{
		allocator   = allocator,
		providers   = make(map[string]Capability_Provider, 8, allocator),
		use_os_clip = use_os_clipboard,
	}
	capability_registry_register(r, bridge.CAP_CLIPBOARD, builtin_clipboard_handler, r)
	capability_registry_register(r, bridge.CAP_FILE_PICKER, builtin_file_picker_handler, r)
	capability_registry_register(r, bridge.CAP_SHARE, builtin_share_handler, r)
	capability_registry_register(r, bridge.CAP_HAPTICS, builtin_haptics_handler, r)
}

capability_registry_destroy :: proc(r: ^Capability_Registry) {
	sync.mutex_lock(&r.mutex)
	defer sync.mutex_unlock(&r.mutex)
	for k, p in r.providers {
		delete(k, r.allocator)
		delete(p.id, r.allocator)
	}
	delete(r.providers)
	delete(r.clipboard_buf, r.allocator)
	delete(r.last_haptic, r.allocator)
	delete(r.last_shared, r.allocator)
}

capability_registry_register :: proc(r: ^Capability_Registry, id: string, cb: Capability_Handler_Fn, user: rawptr) {
	sync.mutex_lock(&r.mutex)
	defer sync.mutex_unlock(&r.mutex)
	if id in r.providers {
		k, prev := delete_key(&r.providers, id)
		delete(k, r.allocator)
		delete(prev.id, r.allocator)
	}
	r.providers[strings.clone(id, r.allocator)] = Capability_Provider{
		id   = strings.clone(id, r.allocator),
		cb   = cb,
		user = user,
	}
}

capability_registry_unregister :: proc(r: ^Capability_Registry, id: string) {
	sync.mutex_lock(&r.mutex)
	defer sync.mutex_unlock(&r.mutex)
	if id in r.providers {
		k, prev := delete_key(&r.providers, id)
		delete(k, r.allocator)
		delete(prev.id, r.allocator)
	}
}

capability_registry_ids :: proc(r: ^Capability_Registry, allocator := context.allocator) -> []string {
	sync.mutex_lock(&r.mutex)
	defer sync.mutex_unlock(&r.mutex)
	out := make([]string, len(r.providers), allocator)
	i := 0
	for k in r.providers {
		out[i] = strings.clone(k, allocator)
		i += 1
	}
	slice.sort(out)
	return out
}

capability_registry_invoke :: proc(
	r: ^Capability_Registry,
	capability_id: string,
	method: string,
	payload_json: string,
	allocator := context.allocator,
) -> string {
	sync.mutex_lock(&r.mutex)
	prov, ok := r.providers[capability_id]
	sync.mutex_unlock(&r.mutex)
	if !ok || prov.cb == nil {
		return fmt.aprintf(`{{"error":"unknown_capability","capability":"%s"}}`, capability_id, allocator = allocator)
	}
	return prov.cb(prov.user, method, payload_json, allocator)
}

// Off-UI-thread async capability invocation (`SPEC.md` §4.3 — zero blocking I/O on Main/UI thread).
Async_Cap_Completion :: #type proc(user: rawptr, result_json: string)

@(private = "file")
Async_Cap_Job :: struct {
	reg:        ^Capability_Registry,
	cap_id:     string,
	method:     string,
	payload:    string,
	on_done:    Async_Cap_Completion,
	user:       rawptr,
	allocator:  runtime.Allocator,
}

capability_registry_invoke_async :: proc(
	r: ^Capability_Registry,
	capability_id: string,
	method: string,
	payload_json: string,
	on_done: Async_Cap_Completion,
	user: rawptr,
) -> ^thread.Thread {
	job := new(Async_Cap_Job, r.allocator)
	job^ = Async_Cap_Job{
		reg       = r,
		cap_id    = strings.clone(capability_id, r.allocator),
		method    = strings.clone(method, r.allocator),
		payload   = strings.clone(payload_json, r.allocator),
		on_done   = on_done,
		user      = user,
		allocator = r.allocator,
	}
	worker :: proc(t: ^thread.Thread) {
		j := (^Async_Cap_Job)(t.data)
		alloc := j.allocator
		res := capability_registry_invoke(j.reg, j.cap_id, j.method, j.payload, alloc)
		if j.on_done != nil {
			j.on_done(j.user, res)
		}
		delete(res, alloc)
		delete(j.cap_id, alloc)
		delete(j.method, alloc)
		delete(j.payload, alloc)
		free(j, alloc)
	}
	th := thread.create(worker)
	if th != nil {
		th.data = job
		thread.start(th)
	} else {
		delete(job.cap_id, r.allocator)
		delete(job.method, r.allocator)
		delete(job.payload, r.allocator)
		free(job, r.allocator)
	}
	return th
}

// ---- Locked §8.2 Built-In Privacy-Safe Capability Implementations ----------

// 1. `fyre.clipboard`: `read` -> `{"text": string|null}`, `write` ({text}) -> `{"ok": bool}`.
@(private = "file")
builtin_clipboard_handler :: proc(user: rawptr, method: string, payload_json: string, allocator: runtime.Allocator) -> string {
	r := (^Capability_Registry)(user)
	switch method {
	case "read":
		text := ""
		has_text := false
		if r.use_os_clip && sdl3.HasClipboardText() {
			if cstr := sdl3.GetClipboardText(); cstr != nil {
				text = strings.clone(string(cstring(cstr)), context.temp_allocator)
				sdl3.free(rawptr(cstr))
				has_text = true
			}
		}
		if !has_text {
			sync.mutex_lock(&r.mutex)
			if len(r.clipboard_buf) > 0 {
				text = strings.clone(r.clipboard_buf, context.temp_allocator)
				has_text = true
			}
			sync.mutex_unlock(&r.mutex)
		}
		if !has_text {
			return strings.clone(`{"text":null}`, allocator)
		}
		b := strings.builder_make(0, len(text) + 16, allocator)
		strings.write_string(&b, `{"text":`)
		bridge.write_json_escaped_string(&b, text)
		strings.write_byte(&b, '}')
		return strings.to_string(b)

	case "write":
		parsed, err := json.parse_string(payload_json, .JSON, false, context.temp_allocator)
		if err != .None {
			return strings.clone(`{"error":"invalid_json"}`, allocator)
		}
		obj, is_obj := parsed.(json.Object)
		if !is_obj {
			return strings.clone(`{"error":"invalid_payload"}`, allocator)
		}
		txt_val, has_txt := obj["text"]
		if !has_txt {
			return strings.clone(`{"error":"missing_required_field","field":"text"}`, allocator)
		}
		txt_str, is_str := txt_val.(json.String)
		if !is_str {
			return strings.clone(`{"error":"invalid_field_type","field":"text"}`, allocator)
		}
		ok := true
		if r.use_os_clip {
			ctext := strings.clone_to_cstring(txt_str, context.temp_allocator)
			ok = bool(sdl3.SetClipboardText(ctext))
		}
		sync.mutex_lock(&r.mutex)
		delete(r.clipboard_buf, r.allocator)
		r.clipboard_buf = strings.clone(txt_str, r.allocator)
		sync.mutex_unlock(&r.mutex)
		return strings.clone(`{"ok":true}` if ok else `{"ok":false}`, allocator)
	}
	return strings.clone(`{"error":"unsupported_method"}`, allocator)
}

// 2. `fyre.filePicker`: `pick` ONLY (`{"files":[], "cancelled":bool}`).
// Explicitly FORBIDS `list`, `listDirectory`, `readdir`, `scan` (`SPEC.md` §8.2).
@(private = "file")
builtin_file_picker_handler :: proc(user: rawptr, method: string, payload_json: string, allocator: runtime.Allocator) -> string {
	_ = user
	_ = payload_json
	switch method {
	case "pick":
		// User-initiated picker (headless / non-interactive cancels cleanly without touching filesystem).
		return strings.clone(`{"files":[],"cancelled":true}`, allocator)
	case "list", "listDirectory", "readdir", "scan":
		return strings.clone(`{"error":"forbidden_method","message":"Arbitrary directory listing is forbidden by Fyre security policy."}`, allocator)
	}
	return strings.clone(`{"error":"unsupported_method"}`, allocator)
}

// 3. `fyre.share`: `share` (`{title?, text?, url?}`) -> `{"shared": bool, "cancelled": bool}`.
// Enforces strict `http`/`https` allowlist (`file://`, `javascript:`, etc. REJECTED!).
@(private = "file")
builtin_share_handler :: proc(user: rawptr, method: string, payload_json: string, allocator: runtime.Allocator) -> string {
	r := (^Capability_Registry)(user)
	if method != "share" {
		return strings.clone(`{"error":"unsupported_method"}`, allocator)
	}
	if len(strings.trim_space(payload_json)) == 0 {
		return strings.clone(`{"shared":false,"cancelled":true}`, allocator)
	}
	parsed, err := json.parse_string(payload_json, .JSON, false, context.temp_allocator)
	if err != .None {
		return strings.clone(`{"error":"invalid_json"}`, allocator)
	}
	obj, is_obj := parsed.(json.Object)
	if !is_obj {
		return strings.clone(`{"error":"invalid_payload"}`, allocator)
	}
	share_summary := ""
	if url_val, has_url := obj["url"]; has_url {
		url_str, is_str := url_val.(json.String)
		if !is_str {
			return strings.clone(`{"error":"invalid_url"}`, allocator)
		}
		if _, uerr := bridge.sanitize_url(url_str, .Share); uerr != .None {
			return strings.clone(`{"error":"disallowed_url_scheme","message":"fyre.share only permits http:// and https:// URLs."}`, allocator)
		}
		share_summary = url_str
	} else if txt_val, has_txt := obj["text"]; has_txt {
		if s, ok := txt_val.(json.String); ok { share_summary = s }
	} else if title_val, has_title := obj["title"]; has_title {
		if s, ok := title_val.(json.String); ok { share_summary = s }
	}

	sync.mutex_lock(&r.mutex)
	delete(r.last_shared, r.allocator)
	r.last_shared = strings.clone(share_summary, r.allocator)
	sync.mutex_unlock(&r.mutex)
	return strings.clone(`{"shared":true,"cancelled":false}`, allocator)
}

// 4. `fyre.haptics`: `trigger` (`{style}`) -> `{"ok": bool}`.
@(private = "file")
builtin_haptics_handler :: proc(user: rawptr, method: string, payload_json: string, allocator: runtime.Allocator) -> string {
	r := (^Capability_Registry)(user)
	if method != "trigger" {
		return strings.clone(`{"error":"unsupported_method"}`, allocator)
	}
	parsed, err := json.parse_string(payload_json, .JSON, false, context.temp_allocator)
	if err != .None {
		return strings.clone(`{"error":"invalid_json"}`, allocator)
	}
	obj, is_obj := parsed.(json.Object)
	if !is_obj {
		return strings.clone(`{"error":"invalid_payload"}`, allocator)
	}
	style_val, has_style := obj["style"]
	if !has_style {
		return strings.clone(`{"error":"missing_required_field","field":"style"}`, allocator)
	}
	style_str, is_str := style_val.(json.String)
	if !is_str {
		return strings.clone(`{"error":"invalid_field_type","field":"style"}`, allocator)
	}
	switch style_str {
	case "light", "medium", "heavy", "selection", "success", "warning", "error":
		sync.mutex_lock(&r.mutex)
		r.haptic_count += 1
		delete(r.last_haptic, r.allocator)
		r.last_haptic = strings.clone(style_str, r.allocator)
		sync.mutex_unlock(&r.mutex)
		return strings.clone(`{"ok":true}`, allocator)
	}
	return strings.clone(`{"error":"invalid_haptic_style"}`, allocator)
}
