package fyre_location

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:strings"
import bridge "fyre:bridge"
import fyre "fyre:skald"

// Layer-3 Strictly Opt-In Geolocation Capability (`fyre.geolocation`, `SPEC.md` §8.2 & §8.4).
// NEVER imported by Layer 2 (`packages/skald`), showcase, or starter binaries!
//
// Security Policy (`fyre-tck/fixtures/capabilities/schemas.json`):
// - MUST NEVER return hardcoded fake coordinates (SF/Denver/Apple Park).
// - MUST return `{"error":"unavailable"}` or `{"error":"permission_denied"}` when real
//   OS location hardware/permission is absent.
// - MUST validate finite floats & bounds (`latitude in [-90, 90]`, `longitude in [-180, 180]`, `accuracy >= 0`).

Location_Reading :: struct {
	latitude:  f64,
	longitude: f64,
	accuracy:  f64,
	timestamp: f64,
}

Location_Hardware_Provider :: #type proc(user: rawptr) -> (reading: Location_Reading, status: Location_Status)

Location_Status :: enum {
	Unavailable,
	Permission_Denied,
	OK,
}

Location_Module :: struct {
	provider: Location_Hardware_Provider,
	user:     rawptr,
}

register_location_capability :: proc(engine: ^fyre.Fyre_Engine, mod: ^Location_Module) {
	fyre.engine_register_capability(engine, bridge.CAP_GEOLOCATION, location_capability_handler, mod)
}

location_capability_handler :: proc(
	user: rawptr,
	method: string,
	payload_json: string,
	allocator: runtime.Allocator,
) -> string {
	_ = payload_json
	if method != "getCurrentPosition" {
		return strings.clone(`{"error":"unsupported_method"}`, allocator)
	}
	mod := (^Location_Module)(user)
	if mod == nil || mod.provider == nil {
		return strings.clone(`{"error":"unavailable"}`, allocator)
	}
	reading, status := mod.provider(mod.user)
	switch status {
	case .Unavailable:
		return strings.clone(`{"error":"unavailable"}`, allocator)
	case .Permission_Denied:
		return strings.clone(`{"error":"permission_denied"}`, allocator)
	case .OK:
		if !is_valid_location_reading(reading) {
			return strings.clone(`{"error":"unavailable"}`, allocator)
		}
		return fmt.aprintf(
			`{{"latitude":%.6f,"longitude":%.6f,"accuracy":%.2f,"timestamp":%.0f}}`,
			reading.latitude, reading.longitude, reading.accuracy, reading.timestamp,
			allocator = allocator,
		)
	}
	return strings.clone(`{"error":"unavailable"}`, allocator)
}

is_valid_location_reading :: proc(r: Location_Reading) -> bool {
	if math.is_nan(r.latitude) || math.is_inf(r.latitude, 0) { return false }
	if math.is_nan(r.longitude) || math.is_inf(r.longitude, 0) { return false }
	if math.is_nan(r.accuracy) || math.is_inf(r.accuracy, 0) { return false }
	if math.is_nan(r.timestamp) || math.is_inf(r.timestamp, 0) { return false }
	if r.latitude < -90.0 || r.latitude > 90.0 { return false }
	if r.longitude < -180.0 || r.longitude > 180.0 { return false }
	if r.accuracy < 0.0 { return false }
	return true
}
