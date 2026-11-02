class_name PingPongBall
extends RigidBody3D

signal table_bounced(world_position: Vector3, speed: float, side: int)
signal table_edge_touched(world_position: Vector3, speed: float, normal: Vector3)
signal net_touched(world_position: Vector3, speed: float)
signal floor_bounced(world_position: Vector3, speed: float)
signal paddle_hit(paddle, contact_position: Vector3, impact_speed: float, normal: Vector3)
signal launched(world_position: Vector3)
signal released(world_position: Vector3)
signal left_play_area(world_position: Vector3)

const TRAIL_MAX_POINTS := 14
const SHADOW_SHADER := """
shader_type spatial;
render_mode unshaded, blend_mix, cull_disabled;
uniform vec4 shadow_color : source_color = vec4(0.0, 0.0, 0.0, 0.14);
void fragment() {
	vec2 p = UV - vec2(0.5);
	float d = length(p) * 2.0;
	ALBEDO = shadow_color.rgb;
	ALPHA = smoothstep(1.0, 0.12, d) * shadow_color.a;
}
"""

var active := false
var held := false
var grabbed := false
var grabbable := false
var on_table := false
var simulation_enabled := true

var paddles: Array = []
var last_hit_by = null
var last_hit_side := 0
var rally_hits := 0
var bounces_since_hit := 0
var player_bounces_since_hit := 0
var ai_bounces_since_hit := 0
var last_bounce_side := 0
var is_serve := false

# Compatibility properties: game logic reads ball.velocity / ball.spin.
var velocity: Vector3:
	get:
		return linear_velocity
	set(value):
		linear_velocity = value
		# A toss/launch can contact before the next _physics_process snapshot.
		_last_velocity = value

var spin: Vector3:
	get:
		return angular_velocity
	set(value):
		angular_velocity = value
		_last_spin = value

var _last_velocity := Vector3.ZERO
var _last_spin := Vector3.ZERO
var last_rubber_normal_speed := 0.0
var last_rubber_tangential_speed := 0.0
var last_rubber_reached_limit := false
# Immutable inputs for this hit; observers must not resample a recoiling bat.
var last_hit_incoming_velocity := Vector3.ZERO
var last_hit_incoming_spin := Vector3.ZERO
var last_hit_paddle_velocity := Vector3.ZERO
var last_hit_used_rubber := false
# Contact-monitor pairs can flicker while a ball remains against the rubber.
# Require a geometric gap as well as absence from the solver before rearming.
const PADDLE_SEPARATION_GAP := 0.002
# A continuing stroke can genuinely separate and reenter after 93–110ms.
# Suppress these same-swing recollisions independently of manifold lifetime.
const PADDLE_RECONTACT_GUARD_MS := 150
var _paddle_contact_episodes: Dictionary = {}
var _paddle_hit_ms: Dictionary = {}
var _last_accepted_paddle_id := 0
var _solver_paddle_contacts: Dictionary = {}
var _paddle_separation_query: PhysicsShapeQueryParameters3D
var last_contact_normal := Vector3.ZERO
var last_contact_position := Vector3.ZERO
var last_contact_paddle = null
var _last_contact_impulse := Vector3.ZERO
# Jolt rounds this 50 mm box by ~0.5 mm. Keep that upper rim within the
# playing surface without admitting the vertical side (which has normal.y=0).
const TABLE_TOP_CONTACT_TOLERANCE := 0.001
const TABLE_UP_NORMAL_EPSILON := 0.0001
var last_table_normal := Vector3.ZERO
var last_table_position := Vector3.ZERO
var _table_contacts: Dictionary = {}
var _trail_points: Array = []
var _trail_mesh: ImmediateMesh
var _trail_instance: MeshInstance3D
var _trail_material: StandardMaterial3D
var _visual: Node3D
var _ball_material: StandardMaterial3D
var _shadow: MeshInstance3D
var _shadow_material: ShaderMaterial
var _soft_nets: Array = []


func _ready() -> void:
	mass = GameConstants.BALL_MASS
	inertia = Vector3.ONE * GameConstants.BALL_INERTIA
	gravity_scale = 1.0
	continuous_cd = true
	contact_monitor = true
	max_contacts_reported = 8
	linear_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	angular_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	linear_damp = 0.0
	angular_damp = GameConstants.SPIN_DECAY
	collision_layer = 2
	collision_mask = 4 | 8 | 16 | 32 | 64
	can_sleep = false

	var material := PhysicsMaterial.new()
	material.bounce = 0.0
	# Let each surface define friction. With the old 0.45 cap both the
	# human's 0.72 rubber and the table predictor disagreed with live contacts.
	material.friction = 1.0
	physics_material_override = material

	var shape := SphereShape3D.new()
	shape.radius = GameConstants.BALL_RADIUS
	var collision := CollisionShape3D.new()
	collision.name = "BallCollision"
	collision.shape = shape
	add_child(collision)
	var separation_shape := SphereShape3D.new()
	separation_shape.radius = GameConstants.BALL_RADIUS + PADDLE_SEPARATION_GAP
	_paddle_separation_query = PhysicsShapeQueryParameters3D.new()
	_paddle_separation_query.shape = separation_shape
	_paddle_separation_query.collision_mask = 4
	_paddle_separation_query.exclude = [get_rid()]

	_build_visuals()
	_update_shadow()
	_update_trail()
	body_entered.connect(_on_body_entered)
	freeze = true
	visible = false


func set_paddles(values: Array) -> void:
	paddles = values


func notify_net_contact(world_position: Vector3, speed: float) -> void:
	# SoftNet reports its two-way cloth contact through the same signal as a
	# regular physics net body, so scoring, sound and AI replanning stay intact.
	net_touched.emit(world_position, speed)


func _soft_net_nodes() -> Array:
	if _soft_nets.is_empty():
		_soft_nets = get_tree().get_nodes_in_group("soft_net")
	return _soft_nets


func set_simulation_enabled(value: bool) -> void:
	simulation_enabled = value
	_update_freeze()


func _update_freeze() -> void:
	freeze = not simulation_enabled or not active or held or grabbed


func _reset_ball_tracking() -> void:
	last_hit_by = null
	last_hit_side = 0
	rally_hits = 0
	bounces_since_hit = 0
	player_bounces_since_hit = 0
	ai_bounces_since_hit = 0
	last_bounce_side = 0
	is_serve = false
	_paddle_contact_episodes.clear()
	_paddle_hit_ms.clear()
	_last_accepted_paddle_id = 0
	_solver_paddle_contacts.clear()
	_table_contacts.clear()
	last_table_normal = Vector3.ZERO
	last_table_position = Vector3.ZERO
	last_contact_paddle = null
	last_contact_normal = Vector3.ZERO
	last_contact_position = Vector3.ZERO
	_last_contact_impulse = Vector3.ZERO
	_trail_points.clear()
	_update_trail()


func hold_at(world_position: Vector3) -> void:
	active = false
	held = true
	grabbed = false
	on_table = false
	grabbable = false
	visible = true
	velocity = Vector3.ZERO
	spin = Vector3.ZERO
	global_position = world_position
	_reset_ball_tracking()
	_update_freeze()
	_update_shadow()


func place_on_table(world_position: Vector3) -> void:
	active = false
	held = true
	grabbed = false
	on_table = true
	grabbable = false
	visible = true
	velocity = Vector3.ZERO
	spin = Vector3.ZERO
	global_position = world_position
	_reset_ball_tracking()
	_update_freeze()
	_update_shadow()


func set_grabbable(value: bool) -> void:
	grabbable = value


func grab_into_hand(world_position: Vector3) -> void:
	if not grabbable and not on_table:
		return
	active = false
	held = true
	grabbed = true
	on_table = false
	grabbable = false
	visible = true
	velocity = Vector3.ZERO
	spin = Vector3.ZERO
	global_position = world_position
	_reset_ball_tracking()
	_update_freeze()
	_update_shadow()


func update_grabbed_position(world_position: Vector3) -> void:
	if not grabbed:
		return
	global_position = world_position
	_update_shadow()


func release_from_hand(world_position: Vector3, release_velocity: Vector3,
		release_spin: Vector3) -> void:
	grabbed = false
	held = false
	on_table = false
	grabbable = false
	active = true
	visible = true
	global_position = world_position
	# Unfreeze before writing velocities: a frozen RigidBody3D discards the
	# angular velocity that is assigned while it is still sleeping in the
	# physics server.
	_update_freeze()
	velocity = release_velocity.limit_length(GameConstants.BALL_MAX_SPEED)
	spin = GameConstants.limit_spin(release_spin)
	_reset_ball_tracking()
	is_serve = true
	sleeping = false
	_update_shadow()
	released.emit(world_position)


func cancel_grab() -> void:
	grabbed = false
	held = true
	on_table = false
	grabbable = false
	active = false
	velocity = Vector3.ZERO
	spin = Vector3.ZERO
	_update_freeze()
	_update_shadow()


func update_held_position(world_position: Vector3) -> void:
	if not held:
		return
	global_position = world_position
	_update_shadow()


func toss(toss_velocity: Vector3) -> void:
	if not held:
		return
	held = false
	grabbed = false
	on_table = false
	grabbable = false
	active = true
	_update_freeze()
	velocity = toss_velocity
	spin = Vector3.ZERO
	_reset_ball_tracking()
	is_serve = true
	sleeping = false
	_update_shadow()


func launch_from(world_position: Vector3, initial_velocity: Vector3, initial_spin: Vector3) -> void:
	held = false
	grabbed = false
	on_table = false
	grabbable = false
	active = true
	visible = true
	global_position = world_position
	_update_freeze()
	velocity = initial_velocity.limit_length(GameConstants.BALL_MAX_SPEED)
	spin = GameConstants.limit_spin(initial_spin)
	_reset_ball_tracking()
	is_serve = true
	sleeping = false
	_update_shadow()
	launched.emit(world_position)


func hide_ball() -> void:
	active = false
	held = false
	grabbed = false
	on_table = false
	grabbable = false
	visible = false
	velocity = Vector3.ZERO
	spin = Vector3.ZERO
	_trail_points.clear()
	_update_trail()
	_update_freeze()
	_update_shadow()


func freeze_in_place() -> void:
	active = false
	held = false
	grabbed = false
	on_table = false
	grabbable = false
	velocity = Vector3.ZERO
	spin = Vector3.ZERO
	_update_freeze()
	_update_trail()


func _integrate_forces(state: PhysicsDirectBodyState3D) -> void:
	if simulation_enabled and active and not held and not grabbed:
		# Use this step's velocity, including the last contact result. Applying
		# forces in _physics_process sampled an older velocity across bounces.
		var acceleration := GameConstants.air_acceleration(state.linear_velocity,
				state.angular_velocity) - GameConstants.GRAVITY
		state.apply_central_force(acceleration * mass)
		state.linear_velocity = state.linear_velocity.limit_length(GameConstants.BALL_MAX_SPEED)
		state.angular_velocity = GameConstants.limit_spin(state.angular_velocity)
		# The net is a deformable cloth, not a rigid wall. Resolve its swept
		# contact in the same integration step as the ball's flight.
		for soft_net in _soft_net_nodes():
			if is_instance_valid(soft_net) and soft_net.has_method("resolve_ball"):
				soft_net.resolve_ball(self, state)
	# Contact data comes from the same solver that produces the rebound.
	last_contact_normal = Vector3.ZERO
	last_contact_position = Vector3.ZERO
	last_contact_paddle = null
	_last_contact_impulse = Vector3.ZERO
	last_table_normal = Vector3.ZERO
	last_table_position = Vector3.ZERO
	_table_contacts.clear()
	_solver_paddle_contacts.clear()
	for contact_index in range(state.get_contact_count()):
		var collider := state.get_contact_collider_object(contact_index)
		if collider is Node:
			var normal := state.get_contact_local_normal(contact_index).normalized()
			var contact_point := state.get_contact_local_position(contact_index)
			if collider.is_in_group("paddle"):
				last_contact_normal = normal
				last_contact_position = contact_point
				last_contact_paddle = collider.get_meta("paddle_node", null)
				if is_instance_valid(last_contact_paddle):
					_solver_paddle_contacts[last_contact_paddle.get_instance_id()] = true
				_last_contact_impulse = state.get_contact_impulse(contact_index)
			elif collider.is_in_group("table"):
				# local_position is the BALL witness and can penetrate the box.
				# collider_position is the table witness in world coordinates.
				var surface_point := state.get_contact_collider_position(contact_index)
				var top_contact := _is_table_top_contact(surface_point, normal)
				var collider_id := collider.get_instance_id()
				var previous: Dictionary = _table_contacts.get(collider_id, {})
				# A manifold may include both the upper rim and the side. A later
				# side contact must not overwrite evidence of a legal top touch.
				if previous.is_empty() or (top_contact and not bool(previous["top"])):
					_table_contacts[collider_id] = {
						"normal": normal, "position": surface_point, "top": top_contact,
					}


static func _is_table_top_contact(surface_point: Vector3, normal: Vector3) -> bool:
	# Judge the surface actually touched, not the centre after integration:
	# a shallow edge rebound can already be below/outside the table here.
	# Any upward rim normal is valid; vertical sides and the underside are not.
	return normal.y > TABLE_UP_NORMAL_EPSILON \
			and absf(surface_point.y - GameConstants.TABLE_TOP) <= TABLE_TOP_CONTACT_TOLERANCE \
			and absf(surface_point.x) <= GameConstants.TABLE_HALF_LENGTH + TABLE_TOP_CONTACT_TOLERANCE \
			and absf(surface_point.z) <= GameConstants.TABLE_HALF_WIDTH + TABLE_TOP_CONTACT_TOLERANCE


func _refresh_paddle_contact_episodes() -> void:
	if _paddle_contact_episodes.is_empty():
		return
	var possibly_separated := false
	for paddle_id in _paddle_contact_episodes:
		if not _solver_paddle_contacts.has(paddle_id):
			possibly_separated = true
			break
	if not possibly_separated:
		return
	# body_exited and a missing solver manifold alone are not reliable: thin
	# rotating blades can flicker for a step while still touching the ball.
	# Query the real blade AND handle shapes with a small hysteresis shell.
	_paddle_separation_query.transform = Transform3D(Basis.IDENTITY, global_position)
	var nearby_paddles: Dictionary = {}
	for overlap in get_world_3d().direct_space_state.intersect_shape(_paddle_separation_query, 32):
		var body = overlap.get("collider")
		if is_instance_valid(body) and body.is_in_group("paddle"):
			var paddle = body.get_meta("paddle_node", null)
			if is_instance_valid(paddle):
				nearby_paddles[paddle.get_instance_id()] = true
	for paddle_id in _paddle_contact_episodes.keys():
		if not _solver_paddle_contacts.has(paddle_id) and not nearby_paddles.has(paddle_id):
			_paddle_contact_episodes.erase(paddle_id)


func _physics_process(_delta: float) -> void:
	if not simulation_enabled or not active or held or grabbed:
		return
	_refresh_paddle_contact_episodes()

	# An initial speculative overlap can precede the actual strike. Jolt
	# then keeps the pair touching and sends no second body_entered event.
	# Revisit a persistent contact only when the solver reports a real impulse.
	if is_instance_valid(last_contact_paddle) and _last_contact_impulse.length() > mass * 0.05:
		_on_body_entered(last_contact_paddle)
	_last_spin = spin
	_last_velocity = velocity
	# Set material before the next contact solve using relative NORMAL
	# speed. Tangential brushing creates spin through friction, not bounce.
	for paddle in paddles:
		if is_instance_valid(paddle):
			paddle.prepare_rubber_contact(velocity, global_position)
	# Keep 180 Hz trail samples, but submit its mesh only once per rendered
	# frame in _process. Physics can run multiple times before one draw.
	_sample_trail_points()

	if absf(global_position.x) > GameConstants.ROOM_HALF_X + 2.0 \
			or absf(global_position.z) > GameConstants.ROOM_HALF_Z + 2.0 \
			or global_position.y < -2.0:
		active = false
		_update_freeze()
		left_play_area.emit(global_position)


func _apply_rubber_response(paddle, contact_point: Vector3, normal: Vector3) -> bool:
	if not paddle.has_method("is_rubber_contact") \
			or not paddle.is_rubber_contact(contact_point, normal):
		return false
	var n := normal.normalized()
	var incident_velocity := _last_velocity
	var incident_spin := _last_spin
	var paddle_velocity: Vector3 = paddle.get_impact_velocity(contact_point)
	# The solver normal points out of the paddle. Never flip it to force an
	# approaching hit: a separating overlap is not a second rubber impact.
	var profile: Dictionary = paddle.rubber_profile_for_normal(n)
	var target := GameConstants.rubber_contact(
			n, incident_velocity, incident_spin, paddle_velocity, profile)
	if not bool(target.get("valid", false)):
		return false
	var normal_speed := float(target.get("normal_speed", 0.0))
	if normal_speed < 0.05:
		return false

	# Use the shared analytic contact law for a clean rubber-face hit. Jolt has
	# already found the time of impact and resolved position, but its isotropic
	# PhysicsMaterial cannot express lateral restitution or throw. Replacing
	# the outgoing state here makes the live hit and the AI's pre-shot
	# simulation use the same equations, so planned net clearance is real.
	var target_velocity: Vector3 = target["velocity"]
	var target_spin: Vector3 = target["spin"]
	if (target_velocity - paddle_velocity).dot(n) < 0.0:
		return false
	var before_energy := GameConstants.ball_kinetic_energy_relative(
			incident_velocity, incident_spin, paddle_velocity)
	var after_energy := GameConstants.ball_kinetic_energy_relative(
			target_velocity, target_spin, paddle_velocity)
	if after_energy > before_energy * 1.002 and after_energy > 0.0000001:
		var energy_scale := sqrt(maxf(before_energy * 1.002, 0.0) / after_energy)
		target_velocity = incident_velocity + (target_velocity - incident_velocity) * energy_scale
		target_spin = incident_spin + (target_spin - incident_spin) * energy_scale
	linear_velocity = target_velocity.limit_length(GameConstants.BALL_MAX_SPEED)
	angular_velocity = GameConstants.limit_spin(target_spin)
	last_rubber_normal_speed = normal_speed
	last_rubber_tangential_speed = float(target.get("tangential_speed", 0.0))
	last_rubber_reached_limit = bool(target.get("reached_frictional_limit", false))
	if paddle.has_method("rubber_profile_for_normal"):
		paddle.last_rubber_side = "front" if n.dot(paddle.global_basis.z) >= 0.0 else "back"
		paddle.last_rubber_profile_name = str(profile.get("name", "CUSTOM"))
		paddle.last_surface_restitution = float(target.get("normal_restitution",
				paddle.last_surface_restitution))
		paddle.last_lateral_restitution = float(profile.get("lateral_restitution", 0.6773))
		paddle.last_throw_coefficient = float(profile.get("throw_coefficient", 1.0))
	paddle.last_reached_frictional_limit = last_rubber_reached_limit
	return true


func _on_body_entered(body: Node) -> void:
	if not active:
		return
	if body.is_in_group("paddle"):
		var paddle = body.get_meta("paddle_node", null)
		if paddle == null:
			return
		var paddle_id: int = paddle.get_instance_id()
		# Jolt still resolves persistent contact normally; only the analytic
		# first-impact response and gameplay event are consumed for this episode.
		if _paddle_contact_episodes.has(paddle_id):
			return
		# Guard same-swing recontacts even after a genuine geometric separation.
		# An intervening accepted hit from another paddle permits fast A-B-A.
		# This guard cannot unlock a still-touching episode.
		# Simulation time keeps scoring identical in accelerated/headless runs.
		var now_ms := int(Engine.get_physics_frames() * 1000.0 / Engine.physics_ticks_per_second)
		var last_ms := int(_paddle_hit_ms.get(paddle_id, -1000))
		if _last_accepted_paddle_id == paddle_id and now_ms - last_ms < PADDLE_RECONTACT_GUARD_MS:
			return

		# Jolt finds the contact and resolves position/edge geometry. A clean
		# rubber face is then evaluated by the shared analytic rubber law
		# below. This is a physical contact model, not a scripted aim
		# correction: the AI plans with exactly the same equations.
		var normal := last_contact_normal if last_contact_paddle == paddle else Vector3.ZERO
		if normal == Vector3.ZERO:
			var blade_center: Vector3 = paddle.get_blade_global_position()
			normal = (global_position - blade_center).normalized()
		if normal == Vector3.ZERO:
			normal = (linear_velocity * -1.0).normalized()

		# Apply the contact law once per physical contact, before emitting, so
		# sound, haptics, AI and match rules all observe the same final state.
		var contact_point := last_contact_position if last_contact_paddle == paddle else Vector3.ZERO
		if contact_point == Vector3.ZERO:
			contact_point = global_position - normal * GameConstants.BALL_RADIUS
		last_hit_incoming_velocity = _last_velocity
		last_hit_incoming_spin = _last_spin
		last_hit_paddle_velocity = paddle.get_impact_velocity(contact_point)
		last_hit_used_rubber = false
		last_rubber_normal_speed = 0.0
		last_rubber_tangential_speed = 0.0
		last_rubber_reached_limit = false
		# body_entered also reports speculative/resting overlaps. Count only
		# an approaching impact. Otherwise a departing ball can lose a point
		# with essentially unchanged velocity (recorded at 98.089 s).
		var approach := (_last_velocity - last_hit_paddle_velocity).dot(normal)
		# A contact can be delivered after the scene-tree velocity snapshot
		# already includes Jolt's rebound. Recover its incident state from the
		# solver impulse instead of rejecting a real hit as separating. Zero
		# impulse overlaps still fail the approach gate (double-hit protection).
		if approach >= -0.05 and last_contact_paddle == paddle \
				and _last_contact_impulse.dot(normal) > mass * 0.05:
			_last_velocity = linear_velocity - _last_contact_impulse / mass
			_last_spin = angular_velocity - (contact_point - global_position).cross(
					_last_contact_impulse) / GameConstants.BALL_INERTIA
			last_hit_incoming_velocity = _last_velocity
			last_hit_incoming_spin = _last_spin
			approach = (_last_velocity - last_hit_paddle_velocity).dot(normal)
		if approach >= -0.05:
			return
		last_hit_used_rubber = _apply_rubber_response(paddle, contact_point, normal)
		_paddle_hit_ms[paddle_id] = now_ms
		_last_accepted_paddle_id = paddle_id
		_paddle_contact_episodes[paddle_id] = true

		rally_hits += 1
		bounces_since_hit = 0
		player_bounces_since_hit = 0
		ai_bounces_since_hit = 0
		last_bounce_side = 0
		var impact := maxf(-approach, 0.0)
		if paddle.has_method("on_ball_hit"):
			paddle.on_ball_hit(self, global_position, normal)
		paddle_hit.emit(paddle, global_position, impact, normal)
		return

	if body.is_in_group("table"):
		var contact: Dictionary = _table_contacts.get(body.get_instance_id(), {})
		if contact.is_empty():
			return
		last_table_normal = contact["normal"]
		last_table_position = contact["position"]
		if bool(contact["top"]):
			var side := GameConstants.side_from_x(last_table_position.x)
			bounces_since_hit += 1
			last_bounce_side = side
			if side == GameConstants.SIDE_AI:
				ai_bounces_since_hit += 1
			else:
				player_bounces_since_hit += 1
			table_bounced.emit(global_position, absf(_last_velocity.y), side)
		else:
			table_edge_touched.emit(global_position, _last_velocity.length(), last_table_normal)
		return

	if body.is_in_group("net"):
		net_touched.emit(global_position, _last_velocity.length())
		return

	if body.is_in_group("floor"):
		if absf(_last_velocity.y) > 0.20:
			floor_bounced.emit(global_position, absf(_last_velocity.y))
		return


func _process(_delta: float) -> void:
	if _ball_material != null:
		var target_emission := 0.35
		if grabbable and visible:
			target_emission = 0.55 + sin(Time.get_ticks_msec() * 0.006) * 0.25
		_ball_material.emission_energy_multiplier = lerpf(
			_ball_material.emission_energy_multiplier, target_emission, 0.15
		)
	_update_trail()
	_update_shadow()


func _build_visuals() -> void:
	var ball_material := StandardMaterial3D.new()
	ball_material.albedo_color = Color(0.97, 0.96, 0.92)
	ball_material.roughness = 0.32
	ball_material.metallic = 0.0
	ball_material.emission_enabled = true
	ball_material.emission = Color(0.16, 0.18, 0.2)
	ball_material.emission_energy_multiplier = 0.35

	_ball_material = ball_material
	_visual = Node3D.new()
	_visual.name = "BallVisual"
	add_child(_visual)

	var sphere := SphereMesh.new()
	sphere.radius = GameConstants.BALL_RADIUS
	sphere.height = GameConstants.BALL_RADIUS * 2.0
	sphere.radial_segments = 24
	sphere.rings = 12
	var ball_mesh := MeshInstance3D.new()
	ball_mesh.name = "Ball"
	# Static-light optimization reserves layer 2 for moving lit objects.
	# The ball lives beside Arena, so Arena's layer pass cannot reach it.
	ball_mesh.layers = 2
	ball_mesh.mesh = sphere
	ball_mesh.material_override = ball_material
	# The soft contact shadow below is stable in world space; a second
	# real-time shadow map only adds a crawling, double-darkened edge.
	ball_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_visual.add_child(ball_mesh)

	_trail_mesh = ImmediateMesh.new()
	_trail_material = StandardMaterial3D.new()
	_trail_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_trail_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_trail_material.cull_mode = BaseMaterial3D.CULL_DISABLED
	_trail_material.vertex_color_use_as_albedo = true
	_trail_material.albedo_color = Color(0.55, 0.76, 0.96, 1.0)
	_trail_material.emission_enabled = true
	_trail_material.emission = Color(0.18, 0.32, 0.52)
	_trail_material.emission_energy_multiplier = 0.35

	_trail_instance = MeshInstance3D.new()
	_trail_instance.name = "BallTrail"
	_trail_instance.mesh = _trail_mesh
	_trail_instance.material_override = _trail_material
	_trail_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_trail_instance.top_level = true
	add_child(_trail_instance)

	var shadow_mesh := QuadMesh.new()
	shadow_mesh.size = Vector2(1.0, 1.0)
	_shadow_material = ShaderMaterial.new()
	var shadow_shader := Shader.new()
	shadow_shader.code = SHADOW_SHADER
	_shadow_material.shader = shadow_shader
	_shadow_material.set_shader_parameter("shadow_color", Color(0.0, 0.0, 0.0, 0.14))
	_shadow = MeshInstance3D.new()
	_shadow.name = "BallShadow"
	_shadow.mesh = shadow_mesh
	_shadow.material_override = _shadow_material
	_shadow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_shadow.top_level = true
	_shadow.rotation.x = -PI * 0.5
	add_child(_shadow)


func _sample_trail_points() -> void:
	if not active or held or velocity.length() < 1.8:
		_trail_points.clear()
		return
	if _trail_points.size() == 0:
		_trail_points.append(global_position)
	else:
		var last_point: Vector3 = _trail_points[_trail_points.size() - 1]
		if last_point.distance_to(global_position) > 0.020:
			_trail_points.append(global_position)
			while _trail_points.size() > TRAIL_MAX_POINTS:
				_trail_points.remove_at(0)


func _update_trail() -> void:
	if not is_instance_valid(_trail_mesh):
		return
	# Also sample the rendered pose, as before, without losing the intervening
	# physics samples. A camera move still rebuilds the camera-facing ribbon.
	_sample_trail_points()
	if _trail_points.size() < 2:
		if _trail_mesh.get_surface_count() > 0:
			_trail_mesh.clear_surfaces()
		_trail_instance.visible = false
		return
	_trail_mesh.clear_surfaces()
	_trail_instance.visible = true

	var camera := get_viewport().get_camera_3d()
	var camera_position := Vector3(0.0, 1.6, -3.0)
	if camera != null:
		camera_position = camera.global_position

	_trail_mesh.surface_begin(Mesh.PRIMITIVE_TRIANGLE_STRIP)
	for i in range(_trail_points.size()):
		var point: Vector3 = _trail_points[i]
		var previous_point: Vector3 = _trail_points[maxi(i - 1, 0)]
		var next_point: Vector3 = _trail_points[mini(i + 1, _trail_points.size() - 1)]
		var tangent := next_point - previous_point
		if tangent.length() < 0.0001:
			tangent = Vector3(1.0, 0.0, 0.0)
		var to_camera := camera_position - point
		var side := tangent.cross(to_camera)
		if side.length() < 0.0001:
			side = Vector3(0.0, 0.0, 0.01)
		else:
			side = side.normalized() * lerpf(0.0035, 0.009, float(i) / float(_trail_points.size() - 1))
		var alpha := lerpf(0.0, 0.20, float(i) / float(_trail_points.size() - 1))
		_trail_mesh.surface_set_color(Color(0.72, 0.88, 1.0, alpha))
		_trail_mesh.surface_add_vertex(point - side)
		_trail_mesh.surface_set_color(Color(0.72, 0.88, 1.0, alpha))
		_trail_mesh.surface_add_vertex(point + side)
	_trail_mesh.surface_end()


func _update_shadow() -> void:
	if not is_instance_valid(_shadow):
		return
	if not visible or (not active and not held):
		_shadow.visible = false
		return
	var pos := global_position
	if pos.y <= 0.01:
		_shadow.visible = false
		return

	var surface_y := 0.006
	if absf(pos.x) <= GameConstants.TABLE_HALF_LENGTH and absf(pos.z) <= GameConstants.TABLE_HALF_WIDTH:
		if pos.y > GameConstants.TABLE_TOP:
			surface_y = GameConstants.TABLE_TOP + 0.006
	var height := maxf(pos.y - surface_y, 0.01)
	var diameter := clampf(0.10 + height * 0.04, 0.10, 0.26)
	_shadow.visible = true
	_shadow.global_position = Vector3(pos.x, surface_y, pos.z)
	_shadow.scale = Vector3(diameter, diameter, 1.0)
	# This soft projected shadow is the ball's only shadow in the lightmapped
	# arena; it stays stable while the headset moves and fades with height.
	var alpha := clampf(0.16 - height * 0.040, 0.025, 0.16)
	_shadow_material.set_shader_parameter("shadow_color", Color(0.0, 0.0, 0.0, alpha))
