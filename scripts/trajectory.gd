class_name Trajectory
extends RefCounted

# Native-only trajectory facade. All flight, bounce and net prediction runs in
# Rust `pingpong_core`; this script only keeps the GDScript-facing API and the
# gameplay-owned RNG variation for AI shot selection.

const SIM_DT := 1.0 / 120.0


static func predict_intercept(start_pos: Vector3, start_velocity: Vector3, start_spin: Vector3,
		plane_x: float, max_time: float = 2.6) -> Dictionary:
	var native: Variant = NativePhysics.require_kernel()
	return native.predict_intercept(start_pos, start_velocity, start_spin, plane_x, max_time)


static func return_window(start_pos: Vector3, start_velocity: Vector3, start_spin: Vector3,
		ai_bounces: int, max_time: float = 1.6) -> Array[Dictionary]:
	var native: Variant = NativePhysics.require_kernel()
	return native.return_window(start_pos, start_velocity, start_spin, ai_bounces, max_time)


static func evaluate_first_bounce(start_pos: Vector3, start_velocity: Vector3, start_spin: Vector3,
		max_time: float = 2.2, sim_dt: float = SIM_DT) -> Dictionary:
	var native: Variant = NativePhysics.require_kernel()
	return native.evaluate_first_bounce(start_pos, start_velocity, start_spin, max_time, sim_dt)


static func predict_crossing(start_pos: Vector3, start_velocity: Vector3, start_spin: Vector3,
		plane_x: float, max_time: float = 1.5) -> Dictionary:
	var native: Variant = NativePhysics.require_kernel()
	return native.predict_crossing(start_pos, start_velocity, start_spin, plane_x, max_time)


static func find_shot(from_pos: Vector3, target: Vector3, spin: Vector3,
		max_speed: float = 15.0, rng: RandomNumberGenerator = null) -> Dictionary:
	var native: Variant = NativePhysics.require_kernel()
	var result: Dictionary = native.find_shot(from_pos, target, spin, max_speed)
	if bool(result.get("valid", false)) and rng != null and rng.randf() < 0.18:
		result["velocity"] *= rng.randf_range(0.94, 1.04)
	return result


static func find_serve(origin: Vector3, spin: Vector3,
		rng: RandomNumberGenerator = null) -> Dictionary:
	var native: Variant = NativePhysics.require_kernel()
	var candidates: Array = native.find_serve_candidates(origin, spin)
	if not candidates.is_empty():
		var choice_index := rng.randi_range(0, candidates.size() - 1) if rng != null else 0
		return candidates[choice_index]
	return {"valid": false, "velocity": Vector3(-4.1, -1.6, 0.0), "spin": spin, "bounces": []}


static func _evaluate_serve(origin: Vector3, initial_velocity: Vector3, initial_spin: Vector3) -> Dictionary:
	var native: Variant = NativePhysics.require_kernel()
	return native.evaluate_serve(origin, initial_velocity, initial_spin)
