class_name AIStrokeMotion
extends RefCounted

# One persistent driver per AI. All state and samples are value types; stepping
# allocates no arrays, dictionaries, nodes or closures.
var position := Vector3.ZERO
var velocity := Vector3.ZERO
var acceleration := Vector3.ZERO
var rotation := Quaternion.IDENTITY
var angular_velocity := Vector3.ZERO
var angular_acceleration := Vector3.ZERO
var initialized := false
var _sample_p := Vector3.ZERO
var _sample_v := Vector3.ZERO
var _sample_a := Vector3.ZERO
var _step_velocity := Vector3.ZERO
var _step_angular := Vector3.ZERO


func reset(center: Vector3, basis: Basis) -> void:
	position = center
	rotation = basis.get_rotation_quaternion().normalized()
	stop()
	initialized = true


func stop() -> void:
	velocity = Vector3.ZERO
	acceleration = Vector3.ZERO
	angular_velocity = Vector3.ZERO
	angular_acceleration = Vector3.ZERO
	_step_velocity = Vector3.ZERO
	_step_angular = Vector3.ZERO


func seek(center: Vector3, basis: Basis, dt: float, speed: float,
		max_acceleration: float, angular_speed: float, angular_acceleration_limit: float) -> void:
	seek_position(center, dt, speed, max_acceleration)
	seek_rotation(basis, dt, angular_speed, angular_acceleration_limit)


func seek_position(center: Vector3, dt: float, speed: float, max_acceleration: float) -> void:
	var before := position
	var before_v := velocity
	var wanted_a := (center - position) * 256.0 - velocity * 32.0
	var next_v := (velocity + wanted_a.limit_length(max_acceleration) * dt).limit_length(speed)
	var next_p := position + (velocity + next_v) * (0.5 * dt)
	acceleration = (next_v - velocity) / dt
	velocity = next_v
	position = next_p
	_limit_position(before, before_v, dt, speed, max_acceleration)


func seek_rotation(basis: Basis, dt: float, angular_speed: float, angular_acceleration_limit: float) -> void:
	var before := rotation
	var before_w := angular_velocity
	var error := _rotation_vector(basis.get_rotation_quaternion() * rotation.inverse())
	var wanted_alpha := error * 256.0 - angular_velocity * 32.0
	var next_w := (angular_velocity + wanted_alpha.limit_length(angular_acceleration_limit) * dt).limit_length(angular_speed)
	var turn := (angular_velocity + next_w) * (0.5 * dt)
	_apply_turn(turn)
	angular_acceleration = (next_w - angular_velocity) / dt
	angular_velocity = next_w
	_limit_rotation(before, before_w, dt, angular_speed, angular_acceleration_limit)


func arrive(center: Vector3, end_velocity: Vector3, seconds: float,
		basis: Basis, end_angular: Vector3, angular_seconds: float, dt: float,
		speed: float, max_acceleration: float, angular_speed: float, angular_acceleration_limit: float) -> void:
	arrive_position(center, end_velocity, seconds, dt, speed, max_acceleration)
	arrive_rotation(basis, end_angular, angular_seconds, dt, angular_speed, angular_acceleration_limit)


func arrive_position(center: Vector3, end_velocity: Vector3, seconds: float, dt: float,
		speed: float, max_acceleration: float) -> void:
	var before := position
	var before_v := velocity
	_sample(position, velocity, acceleration, center, end_velocity, seconds, dt)
	var next_v := _sample_v.limit_length(speed)
	var dv := next_v - velocity
	if dv.length() <= max_acceleration * dt + 0.00001 and _sample_p.distance_to(position) <= speed * dt + 0.00001 and (_sample_p - position - (velocity + next_v) * (0.5 * dt)).length() <= max_acceleration * dt * dt:
		position = _sample_p
		acceleration = _sample_a
	else:
		if seconds <= dt:
			next_v = ((center - position) / dt + end_velocity).limit_length(speed)
			dv = next_v - velocity
		next_v = velocity + dv.limit_length(max_acceleration * dt)
		position += (velocity + next_v) * (0.5 * dt)
		acceleration = (next_v - velocity) / dt
	velocity = next_v
	_limit_position(before, before_v, dt, speed, max_acceleration)


# Track a moving orientation after timed arrival. A bounded velocity servo avoids
# repeatedly commanding an already-expired one-step Hermite deadline, which can
# otherwise alternate acceleration signs while the wrist keeps rolling.
func track_rotation(basis: Basis, end_angular: Vector3, dt: float,
		angular_speed: float, angular_acceleration_limit: float) -> void:
	var before := rotation
	var before_w := angular_velocity
	var error := _rotation_vector(basis.get_rotation_quaternion() * rotation.inverse())
	var wanted := (end_angular + error * 60.0).limit_length(angular_speed)
	var next_w := angular_velocity.move_toward(wanted, angular_acceleration_limit * dt)
	_apply_turn((angular_velocity + next_w) * (0.5 * dt))
	angular_velocity = next_w
	angular_acceleration = (next_w - before_w) / dt
	_limit_rotation(before, before_w, dt, angular_speed, angular_acceleration_limit)


func arrive_rotation(basis: Basis, end_angular: Vector3, angular_seconds: float, dt: float,
		angular_speed: float, angular_acceleration_limit: float) -> void:
	var before := rotation
	var before_w := angular_velocity
	var error := _rotation_vector(basis.get_rotation_quaternion() * rotation.inverse())
	_sample(Vector3.ZERO, angular_velocity, angular_acceleration,
			error, end_angular, angular_seconds, dt)
	var next_w := _sample_v.limit_length(angular_speed)
	var dw := next_w - angular_velocity
	var turn := _sample_p
	if dw.length() > angular_acceleration_limit * dt + 0.00001 or turn.length() > angular_speed * dt + 0.00001:
		if angular_seconds <= dt:
			next_w = (error / dt + end_angular).limit_length(angular_speed)
			dw = next_w - angular_velocity
		next_w = angular_velocity + dw.limit_length(angular_acceleration_limit * dt)
		turn = (angular_velocity + next_w) * (0.5 * dt)
		angular_acceleration = (next_w - angular_velocity) / dt
	else:
		angular_acceleration = _sample_a
	_apply_turn(turn)
	angular_velocity = next_w
	_limit_rotation(before, before_w, dt, angular_speed, angular_acceleration_limit)


# Bound derivatives of the published trajectory as well as its endpoint
# derivatives. This also covers a deadline becoming unreachable after a replan.
func _limit_position(before: Vector3, before_v: Vector3, dt: float, speed: float, limit: float) -> void:
	var requested := (position - before) / dt
	var step := _step_velocity.move_toward(requested.limit_length(speed), limit * dt)
	if step.distance_squared_to(requested) > 0.0000000001:
		position = before + step * dt
		velocity = (step + (step - _step_velocity) * 0.5).limit_length(speed)
		acceleration = ((velocity - before_v) / dt).limit_length(limit)
	_step_velocity = step


func _limit_rotation(before: Quaternion, before_w: Vector3, dt: float, speed: float, limit: float) -> void:
	var requested := _rotation_vector(rotation * before.inverse()) / dt
	var step := _step_angular.move_toward(requested.limit_length(speed), limit * dt)
	if step.distance_squared_to(requested) > 0.0000000001:
		rotation = before
		_apply_turn(step * dt)
		angular_velocity = (step + (step - _step_angular) * 0.5).limit_length(speed)
		angular_acceleration = ((angular_velocity - before_w) / dt).limit_length(limit)
	_step_angular = step


# Quintic Hermite interpolation preserves the current velocity/acceleration on
# every replan and reaches the requested contact velocity with zero acceleration.
func _sample(p: Vector3, v: Vector3, a: Vector3, end: Vector3,
		end_v: Vector3, seconds: float, dt: float) -> void:
	if seconds <= dt:
		_sample_p = end + end_v * (dt - maxf(seconds, 0.0))
		_sample_v = end_v
		_sample_a = Vector3.ZERO
		return
	var t := seconds
	var t2 := t * t
	var gap := end - p - v * t - a * (0.5 * t2)
	var vg := end_v - v - a * t
	var ag := -a
	var c3 := (gap * 10.0 - vg * (4.0 * t) + ag * (0.5 * t2)) / (t2 * t)
	var c4 := (gap * -15.0 + vg * (7.0 * t) - ag * t2) / (t2 * t2)
	var c5 := (gap * 6.0 - vg * (3.0 * t) + ag * (0.5 * t2)) / (t2 * t2 * t)
	var h := dt
	_sample_p = p + (v + (a * 0.5 + (c3 + (c4 + c5 * h) * h) * h) * h) * h
	_sample_v = v + (a + (c3 * 3.0 + (c4 * 4.0 + c5 * (5.0 * h)) * h) * h) * h
	_sample_a = a + (c3 * 6.0 + (c4 * 12.0 + c5 * (20.0 * h)) * h) * h


func _rotation_vector(q: Quaternion) -> Vector3:
	q = q.normalized()
	if q.w < 0.0:
		q = Quaternion(-q.x, -q.y, -q.z, -q.w)
	var sine := Vector3(q.x, q.y, q.z).length()
	if sine < 0.0000001:
		return Vector3(q.x, q.y, q.z) * 2.0
	return Vector3(q.x, q.y, q.z) * (2.0 * atan2(sine, q.w) / sine)


func _apply_turn(turn: Vector3) -> void:
	var angle := turn.length()
	if angle > 0.0000001:
		rotation = (Quaternion(turn / angle, angle) * rotation).normalized()
