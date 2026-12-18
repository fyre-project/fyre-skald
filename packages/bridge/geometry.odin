package fyre_bridge

import "core:strings"
import "core:sync"

// Thread-safe GeometrySnapshot handle guarded by an RW_Mutex against concurrent destroy UAF (`SPEC.md` §4.3).
Geometry_Snapshot :: struct {
	lock:   sync.RW_Mutex,
	handle: Crane_Geometry_Ptr,
}

geometry_create :: proc(g: ^Geometry_Snapshot) -> bool {
	sync.rw_mutex_lock(&g.lock)
	defer sync.rw_mutex_unlock(&g.lock)
	if g.handle != nil {
		crane_geometry_destroy(g.handle)
	}
	g.handle = crane_geometry_create()
	return g.handle != nil
}

geometry_destroy :: proc(g: ^Geometry_Snapshot) {
	sync.rw_mutex_lock(&g.lock)
	defer sync.rw_mutex_unlock(&g.lock)
	if g.handle != nil {
		crane_geometry_destroy(g.handle)
		g.handle = nil
	}
}

geometry_reset :: proc(g: ^Geometry_Snapshot) {
	sync.rw_mutex_shared_lock(&g.lock)
	defer sync.rw_mutex_shared_unlock(&g.lock)
	if g.handle == nil { return }
	crane_geometry_reset(g.handle)
}

geometry_update_node :: proc(
	g: ^Geometry_Snapshot,
	node_id: Node_ID,
	frame: C_Rect,
	is_rendered: bool,
	z_order: i64 = 0,
	has_scroll := false,
	scroll := C_Scroll_Metrics{},
	has_rendered_text := false,
	rendered_text := "",
) {
	sync.rw_mutex_shared_lock(&g.lock)
	defer sync.rw_mutex_shared_unlock(&g.lock)
	if g.handle == nil { return }
	crane_geometry_update_node(
		g.handle,
		node_id,
		frame,
		is_rendered,
		z_order,
		has_scroll,
		scroll,
		has_rendered_text,
		c_bytes_from_string(rendered_text),
	)
}

geometry_update_scroll :: proc(g: ^Geometry_Snapshot, node_id: Node_ID, metrics: C_Scroll_Metrics) {
	sync.rw_mutex_shared_lock(&g.lock)
	defer sync.rw_mutex_shared_unlock(&g.lock)
	if g.handle == nil { return }
	crane_geometry_update_scroll(g.handle, node_id, metrics)
}

geometry_remove_node :: proc(g: ^Geometry_Snapshot, node_id: Node_ID) {
	sync.rw_mutex_shared_lock(&g.lock)
	defer sync.rw_mutex_shared_unlock(&g.lock)
	if g.handle == nil { return }
	crane_geometry_remove_node(g.handle, node_id)
}

geometry_update_viewport :: proc(g: ^Geometry_Snapshot, viewport: C_Viewport_Metrics) {
	sync.rw_mutex_shared_lock(&g.lock)
	defer sync.rw_mutex_shared_unlock(&g.lock)
	if g.handle == nil { return }
	crane_geometry_update_viewport(g.handle, viewport)
}

geometry_get_viewport :: proc(g: ^Geometry_Snapshot) -> C_Viewport_Metrics {
	sync.rw_mutex_shared_lock(&g.lock)
	defer sync.rw_mutex_shared_unlock(&g.lock)
	if g.handle == nil { return {} }
	return crane_geometry_get_viewport(g.handle)
}

geometry_hit_test :: proc(g: ^Geometry_Snapshot, x, y: f64) -> (Node_ID, bool) {
	sync.rw_mutex_shared_lock(&g.lock)
	defer sync.rw_mutex_shared_unlock(&g.lock)
	if g.handle == nil { return 0, false }
	id: u64
	ok := crane_geometry_hit_test(g.handle, x, y, &id)
	return id, ok
}

geometry_get_layout_box :: proc(g: ^Geometry_Snapshot, node_id: Node_ID) -> (C_Rect, bool) {
	sync.rw_mutex_shared_lock(&g.lock)
	defer sync.rw_mutex_shared_unlock(&g.lock)
	if g.handle == nil { return {}, false }
	rect: C_Rect
	ok := crane_geometry_get_layout_box(g.handle, node_id, &rect)
	return rect, ok
}

geometry_is_rendered :: proc(g: ^Geometry_Snapshot, node_id: Node_ID) -> bool {
	sync.rw_mutex_shared_lock(&g.lock)
	defer sync.rw_mutex_shared_unlock(&g.lock)
	if g.handle == nil { return false }
	return crane_geometry_is_rendered(g.handle, node_id)
}

geometry_get_scroll :: proc(g: ^Geometry_Snapshot, node_id: Node_ID) -> (C_Scroll_Metrics, bool) {
	sync.rw_mutex_shared_lock(&g.lock)
	defer sync.rw_mutex_shared_unlock(&g.lock)
	if g.handle == nil { return {}, false }
	metrics: C_Scroll_Metrics
	ok := crane_geometry_get_scroll(g.handle, node_id, &metrics)
	return metrics, ok
}

geometry_get_rendered_text :: proc(g: ^Geometry_Snapshot, node_id: Node_ID, allocator := context.allocator) -> (string, bool) {
	sync.rw_mutex_shared_lock(&g.lock)
	defer sync.rw_mutex_shared_unlock(&g.lock)
	if g.handle == nil { return "", false }
	owned: C_Owned_Bytes
	if !crane_geometry_get_rendered_text(g.handle, node_id, &owned) {
		return "", false
	}
	defer crane_bytes_free(owned)
	return strings.clone(string(c_owned_to_slice(owned)), allocator), true
}

geometry_tracked_count :: proc(g: ^Geometry_Snapshot) -> int {
	sync.rw_mutex_shared_lock(&g.lock)
	defer sync.rw_mutex_shared_unlock(&g.lock)
	if g.handle == nil { return 0 }
	return int(crane_geometry_tracked_count(g.handle))
}
