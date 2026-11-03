class_name Trajectory
extends RefCounted

# A lightweight copy of the ball integrator used for AI prediction and shot
# solving. The solver evaluates real trajectories (drag, Magnus, table bounce
# and net) instead of using a simplistic parabola, which makes the robot's
# returns believable and lets it exploit spin.

const SIM_DT := 1.0 / 120.0


static func predict_intercept(start_pos: Vector3, start_velocity: Vector3, start_spin: Vector3,
		plane_x: float, max_time: float = 2.6) -> Dictionary:
	var native: Variant = NativePhysics.kernel()
	if native != null:
		return native.predict_intercept(start_pos, start_velocity, start_spin, plane_x, max_time)
	var pos := start_pos
	var velocity := start_velocity
	var spin := start_spin
	var elapsed := 0.0
	var bounces: Array = []
	var valid_bounce := false
	var surface := GameConstants.table_surface_for_ball()
	var spin_decay := exp(-float(NativePhysics.value("spin_decay", GameConstants.SPIN_DECAY)) * SIM_DT)

	while elapsed < max_time:
		var previous := pos
		velocity += GameConstants.air_acceleration(velocity, spin) * SIM_DT
		spin *= spin_decay
		pos += velocity * SIM_DT
		elapsed += SIM_DT

		# The net is a solid obstacle for prediction purposes. A ball that
		# clips it cannot be returned as a normal shot.
		if previous.x * pos.x < 0.0:
			var travel_x := pos.x - previous.x
			if absf(travel_x) > 0.000001:
				var net_t := -previous.x / travel_x
				var net_y := previous.y + (pos.y - previous.y) * net_t
				var net_z := previous.z + (pos.z - previous.z) * net_t
				if net_y < GameConstants.NET_TOP + GameConstants.BALL_RADIUS \
						and net_y > GameConstants.TABLE_TOP - GameConstants.BALL_RADIUS \
						and absf(net_z) < GameConstants.NET_HALF_WIDTH:
					return {"valid": false, "reason": "net", "time": elapsed}

		if previous.y > surface and pos.y <= surface and velocity.y < 0.0 \
				and GameConstants.is_on_table(pos.x, pos.z, GameConstants.BALL_RADIUS * 0.4):
			var table_t := (previous.y - surface) / (previous.y - pos.y)
			var bx := previous.x + (pos.x - previous.x) * table_t
			var bz := previous.z + (pos.z - previous.z) * table_t
			pos = Vector3(bx, surface, bz)
			var bounce_result := GameConstants.table_bounce(velocity, spin)
			velocity = bounce_result["velocity"]
			spin = bounce_result["spin"]
			var bounce_side := GameConstants.side_from_x(bx)
			bounces.append({
				"position": pos,
				"side": bounce_side,
				"time": elapsed,
				"velocity": velocity,
			})
			# A serve may bounce once on the server's side before crossing.
			# Any second bounce on the robot's side is already a lost point.
			if bounces.size() > 2:
				return {"valid": false, "reason": "double_bounce", "time": elapsed}
			if bounce_side == GameConstants.SIDE_AI:
				if bounces.size() == 1:
					valid_bounce = true
				elif bounces.size() == 2 and int(bounces[0]["side"]) == GameConstants.SIDE_PLAYER:
					valid_bounce = true
				else:
					return {"valid": false, "reason": "double_bounce", "time": elapsed}
			continue

		if pos.y <= GameConstants.BALL_RADIUS and velocity.y < 0.0:
			return {"valid": false, "reason": "floor", "time": elapsed}

		if valid_bounce and bounces[bounces.size() - 1]["side"] == GameConstants.SIDE_AI \
				and previous.x < plane_x and pos.x >= plane_x:
			var crossing := {
				"valid": true,
				"position": pos,
				"time": elapsed,
				"velocity": velocity,
				"spin": spin,
				"bounce": bounces[0],
			}
			# Reject balls that are already too high, low or wide for the
			# paddle to reach.
			if pos.y < 0.45 or pos.y > 2.1 or absf(pos.z) > 1.35:
				return {"valid": false, "reason": "unreachable", "time": elapsed}
			return crossing

	return {"valid": false, "reason": "timeout", "time": elapsed}


# All reachable times after the legal bounce and before the second bounce.
# A time window handles short balls and sideways motion without an arbitrary
# minimum intercept plane. Integrate at the game's 180 Hz contact cadence.
static func return_window(start_pos: Vector3, start_velocity: Vector3, start_spin: Vector3,
		ai_bounces: int, max_time: float = 1.6) -> Array[Dictionary]:
	var native: Variant = NativePhysics.kernel()
	if native != null:
		return native.return_window(start_pos, start_velocity, start_spin, ai_bounces, max_time)
	var samples: Array[Dictionary] = []
	var pos := start_pos
	var velocity := start_velocity
	var spin := start_spin
	var bounces := ai_bounces
	var player_bounced := false
	var surface := GameConstants.table_surface_for_ball()
	var dt := 1.0 / 180.0
	var spin_decay := exp(-float(NativePhysics.value("spin_decay", GameConstants.SPIN_DECAY)) * dt)
	for index in range(int(max_time / dt)):
		var previous := pos
		velocity += GameConstants.air_acceleration(velocity, spin) * dt
		spin *= spin_decay
		pos += velocity * dt
		if previous.x < 0.0 and pos.x >= 0.0:
			var net_t := -previous.x / (pos.x - previous.x)
			var at_net := previous.lerp(pos, net_t)
			if at_net.y < GameConstants.NET_TOP + GameConstants.BALL_RADIUS \
					and absf(at_net.z) < GameConstants.NET_HALF_WIDTH:
				break
		if previous.y > surface and pos.y <= surface and velocity.y < 0.0 \
				and GameConstants.is_on_table(pos.x, pos.z, GameConstants.BALL_RADIUS * 0.4):
			if pos.x <= 0.0:
				if player_bounced or bounces > 0:
					break
				player_bounced = true
			else:
				bounces += 1
				if bounces >= 2:
					break
			var fraction := (previous.y - surface) / (previous.y - pos.y)
			pos = previous.lerp(pos, fraction)
			pos.y = surface
			var rebound := GameConstants.table_bounce(velocity, spin)
			velocity = rebound["velocity"]
			spin = rebound["spin"]
		if pos.y < 0.35 or pos.x > 2.5 or absf(pos.z) > 1.4:
			break
		if bounces == 1 and index % 3 == 0:
			samples.append({"position": pos, "velocity": velocity, "spin": spin, "time": (index + 1) * dt})
	return samples


static func evaluate_first_bounce(start_pos: Vector3, start_velocity: Vector3, start_spin: Vector3,
		max_time: float = 2.2, sim_dt: float = SIM_DT) -> Dictionary:
	var native: Variant = NativePhysics.kernel()
	if native != null:
		return native.evaluate_first_bounce(start_pos, start_velocity, start_spin, max_time, sim_dt)
	var pos := start_pos
	var velocity := start_velocity
	var spin := start_spin
	var elapsed := 0.0
	var surface := GameConstants.table_surface_for_ball()
	var spin_decay := exp(-float(NativePhysics.value("spin_decay", GameConstants.SPIN_DECAY)) * sim_dt)
	var net_clearance := INF

	while elapsed < max_time:
		var previous := pos
		velocity += GameConstants.air_acceleration(velocity, spin) * sim_dt
		spin *= spin_decay
		pos += velocity * sim_dt
		elapsed += sim_dt

		if previous.x * pos.x < 0.0:
			var travel_x := pos.x - previous.x
			if absf(travel_x) > 0.000001:
				var net_t := -previous.x / travel_x
				var net_y := previous.y + (pos.y - previous.y) * net_t
				var net_z := previous.z + (pos.z - previous.z) * net_t
				net_clearance = net_y - (GameConstants.NET_TOP + GameConstants.BALL_RADIUS)
				if net_clearance < 0.0 and net_y > GameConstants.TABLE_TOP - GameConstants.BALL_RADIUS \
						and absf(net_z) < GameConstants.NET_HALF_WIDTH:
					return {"valid": false, "net_hit": true, "time": elapsed}

		if previous.y > surface and pos.y <= surface and velocity.y < 0.0 \
				and GameConstants.is_on_table(pos.x, pos.z, GameConstants.BALL_RADIUS * 0.4):
			var table_t := (previous.y - surface) / (previous.y - pos.y)
			var bx := previous.x + (pos.x - previous.x) * table_t
			var bz := previous.z + (pos.z - previous.z) * table_t
			return {
				"valid": true,
				"net_hit": false,
				"net_clearance": net_clearance,
				"position": Vector3(bx, surface, bz),
				"side": GameConstants.side_from_x(bx),
				"time": elapsed,
				"velocity": velocity,
			}

		if pos.y <= GameConstants.BALL_RADIUS and velocity.y < 0.0:
			return {"valid": false, "net_hit": false, "time": elapsed, "reason": "floor"}
		if absf(pos.x) > GameConstants.ROOM_HALF_X + 1.0 or absf(pos.z) > GameConstants.ROOM_HALF_Z + 1.0:
			return {"valid": false, "net_hit": false, "time": elapsed, "reason": "out"}

	return {"valid": false, "net_hit": false, "time": elapsed, "reason": "timeout"}


static func predict_crossing(start_pos: Vector3, start_velocity: Vector3, start_spin: Vector3,
		plane_x: float, max_time: float = 1.5) -> Dictionary:
	var native: Variant = NativePhysics.kernel()
	if native != null:
		return native.predict_crossing(start_pos, start_velocity, start_spin, plane_x, max_time)
	# Used once the ball has already bounced legally on the robot's side. We
	# look for a plane crossing *before* the next table bounce; waiting for
	# another bounce would already be a lost point.
	if start_pos.x >= plane_x:
		return {"valid": false, "reason": "behind_plane"}
	var pos := start_pos
	var velocity := start_velocity
	var spin := start_spin
	var elapsed := 0.0
	var surface := GameConstants.table_surface_for_ball()
	var spin_decay := exp(-float(NativePhysics.value("spin_decay", GameConstants.SPIN_DECAY)) * SIM_DT)

	while elapsed < max_time:
		var previous := pos
		velocity += GameConstants.air_acceleration(velocity, spin) * SIM_DT
		spin *= spin_decay
		pos += velocity * SIM_DT
		elapsed += SIM_DT

		if previous.x * pos.x < 0.0:
			var travel_x := pos.x - previous.x
			if absf(travel_x) > 0.000001:
				var net_t := -previous.x / travel_x
				var net_y := previous.y + (pos.y - previous.y) * net_t
				var net_z := previous.z + (pos.z - previous.z) * net_t
				if net_y < GameConstants.NET_TOP + GameConstants.BALL_RADIUS \
						and net_y > GameConstants.TABLE_TOP - GameConstants.BALL_RADIUS \
						and absf(net_z) < GameConstants.NET_HALF_WIDTH:
					return {"valid": false, "reason": "net", "time": elapsed}

		if previous.y > surface and pos.y <= surface and velocity.y < 0.0 \
				and GameConstants.is_on_table(pos.x, pos.z, GameConstants.BALL_RADIUS * 0.4):
			return {"valid": false, "reason": "table_bounce", "time": elapsed}

		if previous.x < plane_x and pos.x >= plane_x:
			return {
				"valid": true,
				"position": pos,
				"time": elapsed,
				"velocity": velocity,
				"spin": spin,
			}

		if pos.y <= GameConstants.BALL_RADIUS and velocity.y < 0.0:
			return {"valid": false, "reason": "floor", "time": elapsed}
		if absf(pos.x) > GameConstants.ROOM_HALF_X or absf(pos.z) > GameConstants.ROOM_HALF_Z:
			return {"valid": false, "reason": "out", "time": elapsed}

	return {"valid": false, "reason": "timeout", "time": elapsed}


static func find_shot(from_pos: Vector3, target: Vector3, spin: Vector3,
		max_speed: float = 15.0, rng: RandomNumberGenerator = null) -> Dictionary:
	var native: Variant = NativePhysics.kernel()
	if native != null:
		var native_result: Dictionary = native.find_shot(from_pos, target, spin, max_speed)
		if bool(native_result.get("valid", false)) and rng != null and rng.randf() < 0.18:
			native_result["velocity"] *= rng.randf_range(0.94, 1.04)
		return native_result
	var flat_target := target - from_pos
	flat_target.y = 0.0
	if flat_target.length() < 0.05:
		flat_target = Vector3(-1.0, 0.0, 0.0)
	flat_target = flat_target.normalized()

	var speeds := [5.5, 6.5, 7.5, 8.5, 9.5, 10.5, 12.0, 13.5, 15.0, 17.0, 19.0]
	var elevations := [-14.0, -10.0, -6.0, -2.0, 2.0, 6.0, 10.0, 14.0, 20.0, 28.0, 36.0]
	var best_score := 1.0e20
	var best_velocity := Vector3.ZERO
	var best_bounce := Vector3.ZERO
	var found := false

	for speed_value in speeds:
		if float(speed_value) > max_speed + 0.75:
			continue
		for elevation_value in elevations:
			var elevation := deg_to_rad(float(elevation_value))
			var candidate := flat_target * (cos(elevation) * float(speed_value))
			candidate.y = sin(elevation) * float(speed_value)
			var result := evaluate_first_bounce(from_pos, candidate, spin)
			if not result["valid"]:
				continue
			if int(result["side"]) != GameConstants.SIDE_PLAYER:
				continue
			var bounce_pos: Vector3 = result["position"]
			if absf(bounce_pos.z) > GameConstants.TABLE_HALF_WIDTH + 0.02:
				continue
			var distance := Vector2(bounce_pos.x - target.x, bounce_pos.z - target.z).length()
			var speed_penalty := absf(float(speed_value) - clampf(flat_target.length() * 8.0, 5.5, max_speed)) * 0.035
			var score := distance + speed_penalty
			if bounce_pos.x > -0.15:
				score += 1.5
			if score < best_score:
				best_score = score
				best_velocity = candidate
				best_bounce = bounce_pos
				found = true

	if found:
		if rng != null and rng.randf() < 0.18:
			best_velocity *= rng.randf_range(0.94, 1.04)
		return {
			"valid": true,
			"velocity": best_velocity,
			"spin": spin,
			"bounce": best_bounce,
			"score": best_score,
		}

	# A safe, high, slow return. This is a last resort and still tries to go
	# over the net instead of handing over a free point.
	var fallback := flat_target * 4.6 + Vector3(0.0, 4.2, 0.0)
	return {
		"valid": false,
		"velocity": fallback,
		"spin": spin,
		"bounce": Vector3(-0.6, GameConstants.TABLE_TOP, 0.0),
	}


static func find_serve(origin: Vector3, spin: Vector3,
		rng: RandomNumberGenerator = null) -> Dictionary:
	var native: Variant = NativePhysics.kernel()
	if native != null:
		var native_candidates: Array = native.find_serve_candidates(origin, spin)
		if not native_candidates.is_empty():
			var choice_index := rng.randi_range(0, native_candidates.size() - 1) if rng != null else 0
			return native_candidates[choice_index]
		return {"valid": false, "velocity": Vector3(-4.1, -1.6, 0.0), "spin": spin, "bounces": []}
	var candidates: Array = []
	var done := false
	# Search fast, useful serves first and stop after a small, varied set.
	for speed_x in [-4.6, -4.1, -5.1, -3.6, -3.1, -2.6, -2.1, -1.1]:
		if done:
			break
		for speed_y in [-1.6, -2.4, -0.8, -3.2, -4.0]:
			if done:
				break
			for speed_z in [-0.55, -0.3, 0.0, 0.3, 0.55]:
				var candidate := Vector3(float(speed_x), float(speed_y), float(speed_z))
				var result := _evaluate_serve(origin, candidate, spin)
				if result["valid"]:
					candidates.append({
						"velocity": candidate,
						"spin": spin,
						"bounces": result["bounces"],
					})
					if candidates.size() >= 6:
						done = true
						break

	if candidates.size() > 0:
		var index := 0
		if rng != null:
			index = rng.randi_range(0, candidates.size() - 1)
		var choice: Dictionary = candidates[index]
		return {
			"valid": true,
			"velocity": choice["velocity"],
			"spin": choice["spin"],
			"bounces": choice["bounces"],
		}

	var fallback := Vector3(-4.1, -1.6, 0.0)
	return {
		"valid": false,
		"velocity": fallback,
		"spin": spin,
		"bounces": [],
	}


static func _evaluate_serve(origin: Vector3, initial_velocity: Vector3, initial_spin: Vector3) -> Dictionary:
	var native: Variant = NativePhysics.kernel()
	if native != null:
		return native.evaluate_serve(origin, initial_velocity, initial_spin)
	var pos := origin
	var velocity := initial_velocity
	var spin := initial_spin
	var elapsed := 0.0
	var bounces: Array = []
	var surface := GameConstants.table_surface_for_ball()
	var spin_decay := exp(-float(NativePhysics.value("spin_decay", GameConstants.SPIN_DECAY)) * SIM_DT)

	while elapsed < 4.0:
		var previous := pos
		velocity += GameConstants.air_acceleration(velocity, spin) * SIM_DT
		spin *= spin_decay
		pos += velocity * SIM_DT
		elapsed += SIM_DT

		if previous.x * pos.x < 0.0:
			var travel_x := pos.x - previous.x
			if absf(travel_x) > 0.000001:
				var net_t := -previous.x / travel_x
				var net_y := previous.y + (pos.y - previous.y) * net_t
				var net_z := previous.z + (pos.z - previous.z) * net_t
				if net_y < GameConstants.NET_TOP + GameConstants.BALL_RADIUS \
						and net_y > GameConstants.TABLE_TOP - GameConstants.BALL_RADIUS \
						and absf(net_z) < GameConstants.NET_HALF_WIDTH:
					return {"valid": false, "bounces": bounces, "net_hit": true}

		if previous.y > surface and pos.y <= surface and velocity.y < 0.0 \
				and GameConstants.is_on_table(pos.x, pos.z, GameConstants.BALL_RADIUS * 0.4):
			var table_t := (previous.y - surface) / (previous.y - pos.y)
			var bx := previous.x + (pos.x - previous.x) * table_t
			var bz := previous.z + (pos.z - previous.z) * table_t
			pos = Vector3(bx, surface, bz)
			var bounce_result := GameConstants.table_bounce(velocity, spin)
			velocity = bounce_result["velocity"]
			spin = bounce_result["spin"]
			bounces.append({
				"position": pos,
				"side": GameConstants.side_from_x(bx),
				"time": elapsed,
			})
			if bounces.size() >= 2:
				var first: Dictionary = bounces[0]
				var second: Dictionary = bounces[1]
				var second_position: Vector3 = second["position"]
				var legal := int(first["side"]) == GameConstants.SIDE_AI \
						and int(second["side"]) == GameConstants.SIDE_PLAYER \
						and absf(second_position.z) <= GameConstants.TABLE_HALF_WIDTH * 0.95
				return {"valid": legal, "bounces": bounces, "net_hit": false}
			continue

		if pos.y <= GameConstants.BALL_RADIUS and velocity.y < 0.0:
			return {"valid": false, "bounces": bounces, "net_hit": false}
		if absf(pos.x) > GameConstants.ROOM_HALF_X or absf(pos.z) > GameConstants.ROOM_HALF_Z:
			return {"valid": false, "bounces": bounces, "net_hit": false}

	return {"valid": false, "bounces": bounces, "net_hit": false}
