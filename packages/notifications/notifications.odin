package fyre_notifications

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:strings"
import bridge "fyre:bridge"
import fyre "fyre:skald"

// Layer-3 Strictly Opt-In Notifications Capability (`fyre.notifications`, `SPEC.md` §8.2 & §8.4).
// NEVER imported by Layer 2 (`packages/skald`), showcase, or starter binaries!

Notification_Permission :: enum {
	Undetermined,
	Granted,
	Denied,
}

Notification_Delivery_Fn :: #type proc(user: rawptr, id: string, title: string, body: string) -> bool

Notifications_Module :: struct {
	permission:  Notification_Permission,
	next_id:     u64,
	deliver_cb:  Notification_Delivery_Fn,
	user:        rawptr,
}

register_notifications_capability :: proc(engine: ^fyre.Fyre_Engine, mod: ^Notifications_Module) {
	fyre.engine_register_capability(engine, bridge.CAP_NOTIFICATIONS, notifications_capability_handler, mod)
}

notifications_capability_handler :: proc(
	user: rawptr,
	method: string,
	payload_json: string,
	allocator: runtime.Allocator,
) -> string {
	mod := (^Notifications_Module)(user)
	switch method {
	case "requestPermission":
		status := "undetermined"
		if mod != nil {
			switch mod.permission {
			case .Granted:      status = "granted"
			case .Denied:       status = "denied"
			case .Undetermined: status = "undetermined"
			}
		}
		return fmt.aprintf(`{{"status":"%s"}}`, status, allocator = allocator)

	case "post":
		parsed, err := json.parse_string(payload_json, .JSON, false, context.temp_allocator)
		if err != .None {
			return strings.clone(`{"error":"invalid_json"}`, allocator)
		}
		obj, is_obj := parsed.(json.Object)
		if !is_obj {
			return strings.clone(`{"error":"invalid_payload"}`, allocator)
		}
		title_val, has_title := obj["title"]
		if !has_title {
			return strings.clone(`{"error":"missing_required_field","field":"title"}`, allocator)
		}
		title_str, is_str := title_val.(json.String)
		if !is_str || len(strings.trim_space(title_str)) == 0 {
			return strings.clone(`{"error":"invalid_field_type","field":"title"}`, allocator)
		}
		body_str := ""
		if bv, hb := obj["body"]; hb {
			if bs, ok := bv.(json.String); ok { body_str = bs }
		}
		notif_id := ""
		if iv, hi := obj["id"]; hi {
			if is, ok := iv.(json.String); ok { notif_id = is }
		}
		if len(notif_id) == 0 {
			seq: u64 = 1
			if mod != nil {
				mod.next_id += 1
				seq = mod.next_id
			}
			notif_id = fmt.tprintf("fyre-notif-%d", seq)
		}

		delivered := false
		if mod != nil && mod.permission == .Granted {
			if mod.deliver_cb != nil {
				delivered = mod.deliver_cb(mod.user, notif_id, title_str, body_str)
			} else {
				delivered = true
			}
		}
		b := strings.builder_make(0, 96, allocator)
		strings.write_string(&b, `{"delivered":`)
		strings.write_string(&b, "true" if delivered else "false")
		strings.write_string(&b, `,"id":`)
		bridge.write_json_escaped_string(&b, notif_id)
		strings.write_byte(&b, '}')
		return strings.to_string(b)
	}
	return strings.clone(`{"error":"unsupported_method"}`, allocator)
}
