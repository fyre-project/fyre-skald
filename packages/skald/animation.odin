package fyre_skald

import "core:math"

// Analytic spring physics solver honoring `prefers-reduced-motion` (`SPEC.md` §10.3).
Spring_State :: struct {
	value:     f32,
	target:    f32,
	velocity:  f32,
	stiffness: f32,
	damping:   f32,
	mass:      f32,
}

spring_init :: proc(initial: f32, stiffness: f32 = 240, damping: f32 = 22, mass: f32 = 1.0) -> Spring_State {
	return Spring_State{
		value     = initial,
		target    = initial,
		stiffness = stiffness,
		damping   = damping,
		mass      = mass if mass > 0 else 1.0,
	}
}

spring_set_target :: proc(s: ^Spring_State, target: f32, reduced_motion := false) {
	s.target = target
	if reduced_motion {
		s.value = target
		s.velocity = 0
	}
}

// Advances spring by `dt` seconds. Returns true while still animating.
// When `reduced_motion` is true, snaps in 0ms immediately (`SPEC.md` §10.3).
spring_step :: proc(s: ^Spring_State, dt: f32, reduced_motion := false) -> bool {
	if reduced_motion {
		s.value = s.target
		s.velocity = 0
		return false
	}
	if abs(s.target - s.value) < 0.05 && abs(s.velocity) < 0.05 {
		s.value = s.target
		s.velocity = 0
		return false
	}
	step_dt := clamp(dt, 0.001, 0.05)
	// Sub-step semi-implicit Euler for unconditional numerical stability
	sub_steps :: 4
	h := step_dt / f32(sub_steps)
	for _ in 0 ..< sub_steps {
		force := -s.stiffness * (s.value - s.target) - s.damping * s.velocity
		accel := force / max(s.mass, 0.01)
		s.velocity += accel * h
		s.value += s.velocity * h
	}
	if math.is_nan(s.value) || math.is_inf(s.value, 0) {
		s.value = s.target
		s.velocity = 0
		return false
	}
	return abs(s.target - s.value) >= 0.05 || abs(s.velocity) >= 0.05
}
