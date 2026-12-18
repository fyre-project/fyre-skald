package fyre_skald

// Hardened Debug-Only DevTools & MCP Server (`SPEC.md` §11.3 & §11.4):
// Compiled strictly under `when ODIN_DEBUG` so Release binaries contain ZERO
// DevTools/MCP listener or debug overlay symbols (`nm` audited in `scripts/benchmark.sh`).

import "base:runtime"
import "core:fmt"
import "core:strings"
import bridge "fyre:bridge"

when !ODIN_DEBUG {
	_ :: runtime
	_ :: fmt
	_ :: strings
	_ :: bridge
}

when ODIN_DEBUG {

DevTools_Server :: struct {
	allocator:  runtime.Allocator,
	active:     bool,
	guard:      bridge.DevTools_Security_Guard,
	info:       bridge.DevTools_Info,
	highlight:  Maybe(bridge.Node_ID),
}

devtools_server_start :: proc(
	srv: ^DevTools_Server,
	engine: ^Fyre_Engine,
	opts: bridge.DevTools_Options,
	allocator := context.allocator,
) -> bool {
	guard, ok := bridge.devtools_guard_create(opts.host, allocator)
	if !ok {
		diagnostics_emit(&engine.diagnostics, bridge.DIAG_DEVTOOLS, .Warning, "general",
			fmt.tprintf("Refused non-loopback DevTools bind host '%s'; only 127.0.0.1 / ::1 allowed.", opts.host))
		return false
	}

	info, st := bridge.mock_host_start_devtools(&engine.host, opts, allocator)
	if st != .OK {
		bridge.devtools_guard_destroy(&guard, allocator)
		diagnostics_emit(&engine.diagnostics, bridge.DIAG_DEVTOOLS, .Warning, "general",
			"Failed to start mock DevTools/MCP session; try ephemeral port 0.")
		return false
	}

	srv^ = DevTools_Server{
		allocator = allocator,
		active    = true,
		guard     = guard,
		info      = info,
	}
	return true
}

devtools_server_stop :: proc(srv: ^DevTools_Server, engine: ^Fyre_Engine) {
	if !srv.active { return }
	bridge.mock_host_stop_devtools(&engine.host)
	bridge.devtools_guard_destroy(&srv.guard, srv.allocator)
	bridge.devtools_info_destroy(&srv.info, srv.allocator)
	srv.active = false
	srv.highlight = nil
}

// Handle an authenticated loopback MCP JSON-RPC tool call (`SPEC.md` §11.3).
devtools_server_handle_mcp_request :: proc(
	srv: ^DevTools_Server,
	engine: ^Fyre_Engine,
	origin_header: string,
	auth_header: string,
	tool_name: string,
	allocator := context.allocator,
) -> (http_status: int, body_json: string) {
	if !srv.active {
		return 503, strings.clone(`{"error":"devtools_inactive"}`, allocator)
	}
	status := bridge.devtools_guard_authorize_request(&srv.guard, origin_header, auth_header)
	if status == 403 {
		return 403, strings.clone(`{"error":"cross_origin_forbidden"}`, allocator)
	}
	if status == 401 {
		return 401, strings.clone(`{"error":"unauthorized_bearer_token"}`, allocator)
	}

	switch tool_name {
	case "fyre.getManifest":
		m, st := bridge.mock_host_query_dialect_manifest(&engine.host, allocator)
		if st != .OK { return 500, strings.clone(`{"error":"manifest_unavailable"}`, allocator) }
		defer bridge.dialect_manifest_destroy(&m, allocator)
		return 200, fmt.aprintf(`{{"dialect":"%s","elements":%d,"modifiers":%d}}`, m.dialect, len(m.elements), len(m.modifiers), allocator = allocator)
	case "fyre.getTree":
		return 200, fmt.aprintf(`{{"nodeCount":%d,"commitCount":%d}}`, bridge.node_store_count(&engine.store), engine.commit_count, allocator = allocator)
	case "fyre.getGeometry":
		return 200, fmt.aprintf(`{{"trackedNodes":%d}}`, bridge.geometry_tracked_count(&engine.geometry), allocator = allocator)
	case "fyre.getDiagnostics":
		return 200, fmt.aprintf(`{{"count":%d}}`, diagnostics_count(&engine.diagnostics), allocator = allocator)
	case:
		return 404, strings.clone(`{"error":"unknown_mcp_tool"}`, allocator)
	}
}

}
