package fyre_motion

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:strings"
import bridge "fyre:bridge"
import fyre "fyre:skald"

// Layer-3 Strictly Opt-In Motion/IMU Capability (`fyre.motion`, `SPEC.md` §8.2 & §8.4).
// NEVER imported by Layer 2 (`packages/skald`), showcase, or starter binaries!
//
// Security Policy (`fyre-tck/fixtures/capabilities/schemas.json`):
// - MUST return `{"error":"unavailable"}` or `{"error":"permission_denied"}` when no real IMU is present.
// - MUST reject non-finite floats (NaN / +/-Inf) across all 6 axes + timestamp.

Motion_Reading :: struct {
	ax, ay, az:          f64,
	alpha, beta, gamma:  f64,
	timestamp:           f64,
}

Motion_Status :: enum {
	Unavailable,
	Permission_Denied,
	OK,
}

Motion_Hardware_Provider :: #type proc(user: rawptr) -> (reading: Motion_Reading, status: Motion_Status)

Motion_Module :: struct {
	provider: Motion_Hardware_Provider,
	user:     rawptr,
}

register_motion_capability :: proc(engine: ^fyre.Fyre_Engine, mod: ^Motion_Module) {
	fyre.engine_register_capability(engine, bridge.CAP_MOTION, motion_capability_handler, mod)
}

motion_capability_handler :: proc(
	user: rawptr,
	method: string,
	payload_json: string,
	allocator: runtime.Allocator,
) -> string {
	_ = payload_json
	if method != "requestCurrentMotion" {
		return strings.clone(`{"error":"unsupported_method"}`, allocator)
	}
	mod := (^Motion_Module)(user)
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
		if !is_valid_motion_reading(reading) {
			return strings.clone(`{"error":"unavailable"}`, allocator)
		}
		return fmt.aprintf(
			`{{"acceleration":{{"x":%.6f,"y":%.6f,"z":%.6f}},"rotationRate":{{"alpha":%.6f,"beta":%.6f,"gamma":%.6f}},"timestamp":%.0f}}`,
			reading.ax, reading.ay, reading.az,
			reading.alpha, reading.beta, reading.gamma,
			reading.timestamp,
			allocator = allocator,
		)
	}
	return strings.clone(`{"error":"unavailable"}`, allocator)
}

is_valid_motion_reading :: proc(r: Motion_Reading) -> bool {
	vals := [7]f64{r.ax, r.ay, r.az, r.alpha, r.beta, r.gamma, r.timestamp}
	for v in vals {
		if math.is_nan(v) || math.is_inf(v, 0) {
			return false
		}
	}
	return true
}
