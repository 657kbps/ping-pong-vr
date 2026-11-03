class_name GameConstants
extends RefCounted

# All dimensions are in metres, all speeds in metres/second and all
# rotational speeds in radians/second. The values follow the ITTF equipment
# rules (40 mm ball, 2.74 x 1.525 m table, 76 cm high, 15.25 cm net).

const SIDE_PLAYER := -1
const SIDE_AI := 1

const TABLE_LENGTH := 2.74
const TABLE_WIDTH := 1.525
const TABLE_TOP := 0.76
const TABLE_THICKNESS := 0.05
const TABLE_HALF_LENGTH := TABLE_LENGTH * 0.5
const TABLE_HALF_WIDTH := TABLE_WIDTH * 0.5

const NET_HEIGHT := 0.1525
const NET_TOP := TABLE_TOP + NET_HEIGHT
const NET_HALF_WIDTH := 0.915

const BALL_RADIUS := 0.02
const BALL_DIAMETER := 0.04
const BALL_MASS := 0.0027
# A hollow shell, not the engine's default solid sphere (2/5 m r^2).
const BALL_INERTIA := (2.0 / 3.0) * BALL_MASS * BALL_RADIUS * BALL_RADIUS

# Physical air model for a 40 mm, 2.7 g ball at sea level:
#   F_drag   = 0.5 * rho * Cd * A * v^2
#   F_magnus = 0.5 * rho * Cl * A * v^2  (direction of spin x velocity)
# With rho=1.225 kg/m^3, Cd=0.45, A=pi*0.02^2 and m=0.0027 kg this gives
# the acceleration coefficients below.  They are applied with
# apply_central_force(), so Jolt still integrates the flight.

# Use the same flight and thin-shell contact parameters for live physics and
# prediction. Rubber elasticity depends on relative normal impact speed.
const GRAVITY := Vector3(0.0, -9.80665, 0.0)
# Reference air coefficients at the middle of the playing-speed range. The
# actual drag and Magnus terms are speed dependent; predict and live physics
# both call air_acceleration() so they cannot drift apart.
const AIR_DRAG := 0.140
const MAGNUS_COEFF := 0.0022
# Sony AI measured CD/CM tables are stored as dimensionless coefficients in
# physics_profiles/measured-v1.json. These factors convert them to the
# acceleration coefficients used below, using rho=1.225 kg/m^3, r=0.02 m,
# m=0.0027 kg (0.28507044 1/m for CD and 0.01520376 for CM).
const AIR_DRAG_PER_CD := 0.28507044
const AIR_MAGNUS_PER_CM := 0.01520376
# Measured 1.8 m flight: about 3.5% spin loss. At a representative 15 m/s
# that is exp(-lambda * 0.12 s) = 0.965, so lambda ~= 0.30 1/s.
const SPIN_DECAY := 0.30

# Fallback one-dimensional curves. measured-v1 uses the full Sony AI
# CD(Re, spin-ratio) table; these zero-spin values are its equivalent k.
const DRAG_SPEED_POINTS := [0.0, 2.5, 7.5, 12.5, 17.5, 30.0, 42.0]
const DRAG_SPEED_VALUES := [0.1568, 0.1568, 0.1397, 0.1340, 0.1340, 0.1340, 0.1340]
# Legacy Magnus fallback; measured-v1 uses CM(v, omega) directly.
const MAGNUS_SPEED_POINTS := [0.0, 6.0, 15.0, 28.0, 42.0]
const MAGNUS_SPEED_VALUES := [1.04, 1.00, 0.98, 0.95, 0.93]
const MAGNUS_SPIN_RATIO_KNEE := 0.35
const MAGNUS_SATURATION_FLOOR := 0.82

const TABLE_RESTITUTION := 0.90
const TABLE_FRICTION := 0.25
const PADDLE_RESTITUTION := 0.82
const PADDLE_SOFT_RESTITUTION := 0.82
const PADDLE_FAST_RESTITUTION := 0.74
const PADDLE_FRICTION := 0.82
const PADDLE_MAX_ANGULAR_SPEED := 70.0

# Rubber is exposed as the same four interpretable quantities Eleven uses:
# normal restitution at rest / at speed, Coulomb friction, tangential
# restitution and a throw (tangential-to-normal) coefficient. Presets are
# products, not lab limits; normalize_rubber_profile() clamps custom values.
const RUBBER_SPEED_DECAY := 12.0
const RUBBER_PRESET_ORDER := ["soft", "balanced", "hard"]
# Normal restitution follows e = e0 + slope * |v_normal|; the tt_rackets
# dataset covers 3.3-11.7 m/s and three inverted-rubber groups. Spin damping
# is the Sony AI measured normal-axis retention (0.805).
const RUBBER_PRESETS := {
	"soft": {
		"name": "SOFT",
		"restitution_at_rest": 0.812,
		"restitution_at_speed": 0.635,
		"restitution_slope_per_m_s": -0.0177,
		"friction": 0.75,
		"lateral_restitution": 0.6012,
		"throw_coefficient": 1.0,
		"spin_damping": 0.805,
	},
	"balanced": {
		"name": "BALANCED",
		"restitution_at_rest": 0.860,
		"restitution_at_speed": 0.665,
		"restitution_slope_per_m_s": -0.0195,
		"friction": 0.82,
		"lateral_restitution": 0.6773,
		"throw_coefficient": 1.0,
		"spin_damping": 0.805,
	},
	"hard": {
		"name": "HARD",
		"restitution_at_rest": 0.914,
		"restitution_at_speed": 0.700,
		"restitution_slope_per_m_s": -0.0214,
		"friction": 0.93,
		"lateral_restitution": 0.7500,
		"throw_coefficient": 1.0,
		"spin_damping": 0.805,
	},
}
const RUBBER_RESTITUTION_REST_LIMITS := Vector2(0.55, 0.95)
const RUBBER_RESTITUTION_SPEED_LIMITS := Vector2(0.50, 0.92)
const RUBBER_FRICTION_LIMITS := Vector2(0.40, 1.20)
const RUBBER_LATERAL_LIMITS := Vector2(0.30, 0.90)
const RUBBER_THROW_LIMITS := Vector2(1.0, 1.35)
const PADDLE_RADIUS := 0.077
# 12 mm collision thickness: 5.5 mm blade + 2 x 2 mm rubber + solver margin.
const PADDLE_HALF_THICKNESS := 0.006
const PADDLE_BLADE_OFFSET := 0.165
const PADDLE_MAX_SPEED := 40.0
const BALL_MAX_SPEED := 42.0
const BALL_MAX_SPIN := 900.0

const ROOM_HALF_X := 8.0
const ROOM_HALF_Z := 6.5


static func sample_curve(points: Array, values: Array, x: float) -> float:
	if points.is_empty() or values.is_empty():
		return 0.0
	var last := mini(points.size(), values.size()) - 1
	if last <= 0 or x <= float(points[0]):
		return float(values[0])
	if x >= float(points[last]):
		return float(values[last])
	for index in range(last):
		var x1 := float(points[index + 1])
		if x <= x1:
			var x0 := float(points[index])
			var t := (x - x0) / maxf(x1 - x0, 0.000001)
			return lerpf(float(values[index]), float(values[index + 1]), clampf(t, 0.0, 1.0))
	return float(values[last])


static func _aero_tables() -> Dictionary:
	var tables: Variant = NativePhysics.value("aero_tables", {})
	return tables if tables is Dictionary else {}


static func _aero_drag_row_cd(row: Dictionary, spin_ratio: float) -> float:
	var points: Array = row.get("spin_points", [])
	var values: Array = row.get("cd_values", [])
	return sample_curve(points, values, spin_ratio)


static func _aero_drag_cd(speed: float, spin: Vector3) -> float:
	var tables := _aero_tables()
	if tables.is_empty():
		return -1.0
	var rows: Variant = tables.get("drag_rows", [])
	if not rows is Array or rows.size() < 2:
		return -1.0
	var first: Dictionary = rows[0]
	var last: Dictionary = rows[rows.size() - 1]
	var spin_ratio := 0.0
	if speed > 0.0001:
		spin_ratio = spin.length() * BALL_RADIUS / speed
	if speed <= float(first["speed"]):
		return _aero_drag_row_cd(first, spin_ratio)
	for index in range(1, rows.size()):
		var current: Dictionary = rows[index]
		if speed <= float(current["speed"]):
			var previous: Dictionary = rows[index - 1]
			var fraction := (speed - float(previous["speed"])) / maxf(float(current["speed"]) - float(previous["speed"]), 0.000001)
			return lerpf(_aero_drag_row_cd(previous, spin_ratio),
					_aero_drag_row_cd(current, spin_ratio), fraction)
	var penultimate: Dictionary = rows[rows.size() - 2]
	var last_speed := minf(speed, 30.0)
	var tail_fraction := (last_speed - float(penultimate["speed"])) / maxf(float(last["speed"]) - float(penultimate["speed"]), 0.000001)
	return lerpf(_aero_drag_row_cd(penultimate, spin_ratio),
			_aero_drag_row_cd(last, spin_ratio), tail_fraction)


static func _aero_magnus_row_cm(row: Dictionary, omega: float) -> float:
	var value: float
	if omega <= float(row["omega_b"]):
		value = float(row["m1"]) * omega + float(row["s"])
	else:
		value = float(row["a"]) * omega * omega + float(row["b"]) * omega + float(row["c"])
	return maxf(value, 0.0)


static func _aero_magnus_cm(speed: float, spin: Vector3) -> float:
	var tables := _aero_tables()
	if tables.is_empty():
		return -1.0
	var rows: Variant = tables.get("magnus_rows", [])
	if not rows is Array or rows.size() < 2:
		return -1.0
	var first: Dictionary = rows[0]
	var last: Dictionary = rows[rows.size() - 1]
	var clamped := clampf(speed, float(first["speed"]), float(last["speed"]))
	var omega := spin.length()
	if clamped <= float(first["speed"]):
		return _aero_magnus_row_cm(first, omega)
	for index in range(1, rows.size()):
		var current: Dictionary = rows[index]
		if clamped <= float(current["speed"]):
			var previous: Dictionary = rows[index - 1]
			var fraction := (clamped - float(previous["speed"])) / maxf(float(current["speed"]) - float(previous["speed"]), 0.000001)
			return lerpf(_aero_magnus_row_cm(previous, omega),
					_aero_magnus_row_cm(current, omega), fraction)
	return _aero_magnus_row_cm(last, omega)


static func drag_coefficient(speed: float, spin: Vector3 = Vector3.ZERO) -> float:
	if not _aero_tables().is_empty():
		var cd := _aero_drag_cd(maxf(speed, 0.0), spin)
		if cd >= 0.0:
			return cd * AIR_DRAG_PER_CD
	return sample_curve(NativePhysics.value("drag_speed_points", DRAG_SPEED_POINTS),
			NativePhysics.value("drag_speed_values", DRAG_SPEED_VALUES), maxf(speed, 0.0))


static func magnus_coefficient(speed: float, spin: Vector3) -> float:
	if not _aero_tables().is_empty():
		var cm := _aero_magnus_cm(maxf(speed, 0.0), spin)
		if cm >= 0.0:
			return cm * AIR_MAGNUS_PER_CM
	var coefficient := float(NativePhysics.value("magnus_coeff", MAGNUS_COEFF)) * sample_curve(
			NativePhysics.value("magnus_speed_points", MAGNUS_SPEED_POINTS),
			NativePhysics.value("magnus_speed_values", MAGNUS_SPEED_VALUES), maxf(speed, 0.0))
	if speed > 0.0001:
		var spin_ratio := spin.length() * BALL_RADIUS / speed
		coefficient *= clampf(float(NativePhysics.value("magnus_spin_ratio_knee", MAGNUS_SPIN_RATIO_KNEE)) / maxf(spin_ratio, 0.0001),
				float(NativePhysics.value("magnus_saturation_floor", MAGNUS_SATURATION_FLOOR)), 1.0)
	return coefficient


static func normalize_rubber_profile(profile: Dictionary) -> Dictionary:
	var at_rest := clampf(float(profile.get("restitution_at_rest", PADDLE_SOFT_RESTITUTION)),
			RUBBER_RESTITUTION_REST_LIMITS.x, RUBBER_RESTITUTION_REST_LIMITS.y)
	var at_speed := clampf(float(profile.get("restitution_at_speed", PADDLE_FAST_RESTITUTION)),
			RUBBER_RESTITUTION_SPEED_LIMITS.x, RUBBER_RESTITUTION_SPEED_LIMITS.y)
	# A rubber cannot be slower at low speed than at high speed without making
	# the normal force curve non-physical. Keep the high-speed endpoint below
	# the rest endpoint and tell callers which preset was requested.
	at_speed = minf(at_speed, at_rest)
	var normalized := {
		"name": str(profile.get("name", "CUSTOM")).to_upper(),
		"restitution_at_rest": at_rest,
		"restitution_at_speed": at_speed,
		"friction": clampf(float(profile.get("friction", PADDLE_FRICTION)),
				RUBBER_FRICTION_LIMITS.x, RUBBER_FRICTION_LIMITS.y),
		"lateral_restitution": clampf(float(profile.get("lateral_restitution", 0.6773)),
				RUBBER_LATERAL_LIMITS.x, RUBBER_LATERAL_LIMITS.y),
		"throw_coefficient": clampf(float(profile.get("throw_coefficient", 1.0)),
				RUBBER_THROW_LIMITS.x, RUBBER_THROW_LIMITS.y),
	}
	if profile.get("restitution_slope_per_m_s", null) != null:
		normalized["restitution_slope_per_m_s"] = clampf(
				float(profile["restitution_slope_per_m_s"]), -0.05, 0.0)
	if profile.get("spin_damping", null) != null:
		normalized["spin_damping"] = clampf(float(profile["spin_damping"]), 0.50, 1.0)
	return normalized


static func rubber_preset(name: String) -> Dictionary:
	return NativePhysics.rubber_preset(name)


static func rubber_restitution(normal_speed: float, profile: Dictionary = {}) -> float:
	var at_rest := PADDLE_SOFT_RESTITUTION
	var at_speed := PADDLE_FAST_RESTITUTION
	if not profile.is_empty():
		at_rest = float(profile.get("restitution_at_rest", at_rest))
		at_speed = float(profile.get("restitution_at_speed", at_speed))
	if profile.get("restitution_slope_per_m_s", null) != null:
		return clampf(at_rest + float(profile["restitution_slope_per_m_s"]) * maxf(normal_speed, 0.0),
				0.40, 0.95)
	return at_speed + (at_rest - at_speed) \
			* exp(-maxf(normal_speed, 0.0) / float(NativePhysics.value("rubber_speed_decay", RUBBER_SPEED_DECAY)))


static func ball_kinetic_energy(velocity: Vector3, spin: Vector3) -> float:
	return 0.5 * BALL_MASS * velocity.length_squared() \
			+ 0.5 * BALL_INERTIA * spin.length_squared()


static func ball_kinetic_energy_relative(velocity: Vector3, spin: Vector3,
		reference_velocity: Vector3) -> float:
	# A moving bat is an energy source, so a passive-rubber check must be made
	# in the bat frame. Using the world frame would wrongly cancel bat speed.
	var relative_velocity := velocity - reference_velocity
	return 0.5 * BALL_MASS * relative_velocity.length_squared() \
			+ 0.5 * BALL_INERTIA * spin.length_squared()


static func rubber_contact(normal: Vector3, incoming_velocity: Vector3,
		incoming_spin: Vector3, paddle_velocity: Vector3, profile: Dictionary) -> Dictionary:
	var native: Variant = NativePhysics.kernel()
	if native != null:
		return native.rubber_contact(normal, incoming_velocity, incoming_spin, paddle_velocity, profile)
	# Analytic thin-shell rubber impact shared by the live contact path, AI
	# shot solving and tests. `normal` points from the blade toward the ball.
	# Jolt still finds the time of impact and handles handle/edge geometry;
	# this function defines the rubber-face response that an isotropic
	# PhysicsMaterial cannot express.
	var n := normal.normalized()
	var contact_offset := -n * BALL_RADIUS
	var relative := incoming_velocity + incoming_spin.cross(contact_offset) - paddle_velocity
	var normal_speed_signed := relative.dot(n)
	if normal_speed_signed >= -0.02:
		return {
			"valid": false,
			"velocity": incoming_velocity,
			"spin": incoming_spin,
			"normal_speed": maxf(-normal_speed_signed, 0.0),
			"tangential_speed": 0.0,
			"reached_frictional_limit": false,
		}
	var normal_speed := -normal_speed_signed
	var restitution := rubber_restitution(normal_speed, profile)
	var friction := float(profile.get("friction", PADDLE_FRICTION))
	var lateral_restitution := float(profile.get("lateral_restitution", 0.6773))
	var tangent := relative - n * normal_speed_signed
	var target_tangent := -tangent * lateral_restitution
	var contact_delta := target_tangent - tangent

	# The tangential impulse is bounded by Coulomb friction. The maximum
	# contact-point speed change for a thin shell is 2.5 * mu * Jn / m.
	var max_contact_delta := 2.5 * friction * (1.0 + restitution) * normal_speed
	var reached_frictional_limit := false
	if contact_delta.length() > max_contact_delta:
		if contact_delta.length() > 0.000001:
			contact_delta = contact_delta.normalized() * max_contact_delta
		else:
			contact_delta = Vector3.ZERO
		reached_frictional_limit = true

	# A tangential impulse at the contact point also changes spin:
	# d_omega = -0.6 / r * (n x d_contact). This is the same thin-shell
	# relation used by the table predictor and keeps live/AI physics aligned.
	var center_delta := contact_delta / 2.5
	var spin_delta := n.cross(contact_delta) * (-0.6 / BALL_RADIUS)
	var normal_out := incoming_velocity + n * ((1.0 + restitution) * normal_speed)
	var outgoing_velocity := normal_out + center_delta
	var outgoing_spin := incoming_spin + spin_delta
	var spin_damping: Variant = profile.get("spin_damping", null)
	if spin_damping != null:
		var normal_spin := outgoing_spin.dot(n)
		outgoing_spin += n * (normal_spin * (float(spin_damping) - 1.0))

	# throwCoefficient > 1.0 converts a little stored tangential energy into
	# normal launch. Product presets keep it at 1.0, i.e. off.
	var throw_coefficient := float(profile.get("throw_coefficient", 1.0))
	if throw_coefficient > 1.0:
		outgoing_velocity += n * ((throw_coefficient - 1.0) * contact_delta.length())

	# Never let the rubber itself create energy. Compare in the bat frame:
	# a moving paddle is allowed to do work on the ball, but the passive
	# restitution and lateral terms must remain dissipative.
	var before_energy := ball_kinetic_energy_relative(
			incoming_velocity, incoming_spin, paddle_velocity)
	var after_energy := ball_kinetic_energy_relative(
			outgoing_velocity, outgoing_spin, paddle_velocity)
	if after_energy > before_energy and after_energy > 0.0000001:
		var scale := sqrt(before_energy / after_energy)
		outgoing_velocity = incoming_velocity + (outgoing_velocity - incoming_velocity) * scale
		outgoing_spin = incoming_spin + (outgoing_spin - incoming_spin) * scale

	return {
		"valid": true,
		"velocity": outgoing_velocity.limit_length(BALL_MAX_SPEED),
		"spin": limit_spin(outgoing_spin),
		"normal_speed": normal_speed,
		"tangential_speed": tangent.length(),
		"normal_restitution": restitution,
		"lateral_restitution": lateral_restitution,
		"friction": friction,
		"contact_delta": contact_delta,
		"reached_frictional_limit": reached_frictional_limit,
	}


static func side_from_x(x: float) -> int:
	return SIDE_AI if x > 0.0 else SIDE_PLAYER


static func is_on_table(x: float, z: float, margin: float = 0.0) -> bool:
	return absf(x) <= TABLE_HALF_LENGTH + margin and absf(z) <= TABLE_HALF_WIDTH + margin


static func table_surface_for_ball() -> float:
	return TABLE_TOP + BALL_RADIUS


static func air_acceleration(velocity: Vector3, spin: Vector3) -> Vector3:
	var native: Variant = NativePhysics.kernel()
	if native != null:
		return native.air_acceleration(velocity, spin)
	var acc := GRAVITY
	var speed := velocity.length()
	if speed > 0.0001:
		acc -= velocity * (drag_coefficient(speed, spin) * speed)
		acc += spin.cross(velocity) * magnus_coefficient(speed, spin)
	return acc


static func limit_spin(value: Vector3) -> Vector3:
	if value.length() > BALL_MAX_SPIN:
		return value.normalized() * BALL_MAX_SPIN
	return value


static func table_coefficients(normal_speed: float) -> Vector2:
	var points: Array = NativePhysics.value("table_speed_points", [])
	if not points.is_empty():
		return Vector2(sample_curve(points, NativePhysics.value("table_restitution_values", []), absf(normal_speed)),
				sample_curve(points, NativePhysics.value("table_friction_values", []), absf(normal_speed)))
	return Vector2(float(NativePhysics.value("table_restitution", TABLE_RESTITUTION)),
			float(NativePhysics.value("table_friction", TABLE_FRICTION)))


static func table_bounce(velocity: Vector3, spin: Vector3) -> Dictionary:
	var native: Variant = NativePhysics.kernel()
	if native != null:
		return native.table_bounce(velocity, spin)
	var coefficients := table_coefficients(absf(velocity.y))
	var restitution := float(coefficients.x)
	var friction := float(coefficients.y)
	# Prediction equivalent of the live Jolt contact: same shell inertia,
	# restitution and Coulomb coefficient. Live contacts are still solved by
	# the engine; this function does not change the ball.
	# Rigid-body impact for a thin spherical shell (I = 2/3 m r^2).
	# The maximum center-of-mass velocity change to stop sliding is 0.40 * slip_speed.
	# Friction impulse is capped by Coulomb friction: mu * normal_impulse.
	var normal := Vector3.UP
	var vertical := velocity.y
	var horizontal := Vector3(velocity.x, 0.0, velocity.z)
	var contact_velocity := horizontal + spin.cross(-normal * BALL_RADIUS)

	var new_velocity := velocity
	new_velocity.y = -vertical * restitution

	var normal_impulse := (1.0 + restitution) * absf(vertical)
	var max_friction_delta := friction * normal_impulse
	var slip_speed := contact_velocity.length()
	var friction_delta := Vector3.ZERO
	if slip_speed > 0.0001:
		var friction_mag := minf(0.40 * slip_speed, max_friction_delta)
		friction_delta = -contact_velocity.normalized() * friction_mag
		new_velocity += friction_delta

	# Spin delta from contact friction torque: delta_omega = 1.5 / r * (-normal x delta_v)
	var new_spin := spin + (-normal.cross(friction_delta)) * (1.5 / BALL_RADIUS)

	return {
		"velocity": new_velocity.limit_length(BALL_MAX_SPEED),
		"spin": limit_spin(new_spin),
		"impact_speed": absf(vertical),
	}
