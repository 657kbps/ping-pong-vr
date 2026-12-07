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
# the reference acceleration coefficients below. Rust integrates ball flight;
# Jolt hosts only paddle rigid bodies and controller tracking.

# Use the same flight and thin-shell contact parameters for live physics and
# prediction. Rubber elasticity depends on relative normal impact speed.
const GRAVITY := Vector3(0.0, -9.80665, 0.0)
# Reference air coefficients at the middle of the playing-speed range. The
# actual drag and Magnus terms are speed dependent; predict and live physics
# both call air_acceleration() so they cannot drift apart.
const AIR_DRAG := 0.140
const MAGNUS_COEFF := 0.0022
# Sony AI measured CD/CM tables are stored as dimensionless coefficients in
# physics_profiles/default.json (profile_id: measured-v5). These factors convert them to the
# acceleration coefficients used below, using rho=1.225 kg/m^3, r=0.02 m,
# m=0.0027 kg (0.28507044 1/m for CD and 0.01520376 for CM).
const AIR_DRAG_PER_CD := 0.28507044
const AIR_MAGNUS_PER_CM := 0.01520376
# Measured 1.8 m flight: about 3.5% spin loss. At a representative 15 m/s
# that is exp(-lambda * 0.12 s) = 0.965, so lambda ~= 0.30 1/s.
const SPIN_DECAY := 0.30

# Legacy one-dimensional reference curves. measured-v5 uses the full Sony AI
# CD(Re, spin-ratio) table; these zero-spin values are its equivalent k.
const DRAG_SPEED_POINTS := [0.0, 2.5, 7.5, 12.5, 17.5, 30.0, 42.0]
const DRAG_SPEED_VALUES := [0.125431, 0.125431, 0.11174761, 0.13398311, 0.13398311, 0.13398311, 0.13398311]
# Legacy Magnus reference; measured-v5 uses CM(v, omega) directly.
const MAGNUS_SPEED_POINTS := [0.0, 6.0, 15.0, 28.0, 42.0]
const MAGNUS_SPEED_VALUES := [1.0, 1.0, 1.0, 1.0, 1.0]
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
		"restitution_at_rest": 0.813,
		"restitution_at_speed": 0.634,
		"restitution_slope_per_m_s": -0.0179,
		"friction": 0.60,
		"lateral_restitution": 0.65,
		"throw_coefficient": 1.0,
		"spin_damping": 0.805,
	},
	"balanced": {
		"name": "BALANCED",
		"restitution_at_rest": 0.870,
		"restitution_at_speed": 0.685,
		"restitution_slope_per_m_s": -0.0185,
		"friction": 0.60,
		"lateral_restitution": 0.65,
		"throw_coefficient": 1.0,
		"spin_damping": 0.805,
	},
	"hard": {
		"name": "HARD",
		"restitution_at_rest": 0.917,
		"restitution_at_speed": 0.700,
		"restitution_slope_per_m_s": -0.0217,
		"friction": 0.60,
		"lateral_restitution": 0.65,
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


static func normalize_rubber_profile(profile: Dictionary) -> Dictionary:
	var at_rest := clampf(float(profile.get("restitution_at_rest", PADDLE_SOFT_RESTITUTION)),
			RUBBER_RESTITUTION_REST_LIMITS.x, RUBBER_RESTITUTION_REST_LIMITS.y)
	var at_speed := clampf(float(profile.get("restitution_at_speed", PADDLE_FAST_RESTITUTION)),
			RUBBER_RESTITUTION_SPEED_LIMITS.x, RUBBER_RESTITUTION_SPEED_LIMITS.y)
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
	var native: Variant = NativePhysics.require_kernel()
	if profile.is_empty():
		profile = rubber_preset("balanced")
	return native.rubber_restitution(normal_speed, profile)


static func ball_kinetic_energy(velocity: Vector3, spin: Vector3) -> float:
	return 0.5 * BALL_MASS * velocity.length_squared() \
			+ 0.5 * BALL_INERTIA * spin.length_squared()


static func ball_kinetic_energy_relative(velocity: Vector3, spin: Vector3,
		reference_velocity: Vector3) -> float:
	var relative_velocity := velocity - reference_velocity
	return 0.5 * BALL_MASS * relative_velocity.length_squared() \
			+ 0.5 * BALL_INERTIA * spin.length_squared()


static func rubber_contact(normal: Vector3, incoming_velocity: Vector3,
		incoming_spin: Vector3, paddle_velocity: Vector3, profile: Dictionary) -> Dictionary:
	var native: Variant = NativePhysics.require_kernel()
	return native.rubber_contact(normal, incoming_velocity, incoming_spin, paddle_velocity, profile)


static func side_from_x(x: float) -> int:
	return SIDE_AI if x > 0.0 else SIDE_PLAYER


static func is_on_table(x: float, z: float, margin: float = 0.0) -> bool:
	return absf(x) <= TABLE_HALF_LENGTH + margin and absf(z) <= TABLE_HALF_WIDTH + margin


static func table_surface_for_ball() -> float:
	return TABLE_TOP + BALL_RADIUS


static func air_acceleration(velocity: Vector3, spin: Vector3) -> Vector3:
	var native: Variant = NativePhysics.require_kernel()
	return native.air_acceleration(velocity, spin)


static func limit_spin(value: Vector3) -> Vector3:
	if value.length() > BALL_MAX_SPIN:
		return value.normalized() * BALL_MAX_SPIN
	return value


static func drag_coefficient(speed: float, spin: Vector3 = Vector3.ZERO) -> float:
	var native: Variant = NativePhysics.require_kernel()
	return native.drag_coefficient_at(speed, spin)


static func magnus_coefficient(speed: float, spin: Vector3) -> float:
	var native: Variant = NativePhysics.require_kernel()
	return native.magnus_coefficient(speed, spin)


static func table_coefficients(normal_speed: float) -> Vector2:
	var native: Variant = NativePhysics.require_kernel()
	return native.table_coefficients(normal_speed)


static func table_bounce(velocity: Vector3, spin: Vector3) -> Dictionary:
	var native: Variant = NativePhysics.require_kernel()
	return native.table_bounce(velocity, spin)
