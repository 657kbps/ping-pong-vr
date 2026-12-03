class_name AIBodyMotion
extends RefCounted

# Invisible right-handed skeleton. Forearm length includes wrist-to-grip distance.
# One fixed-size instance; no nodes, collections or per-step allocations.
const UPPER_ARM := 0.34
const FOREARM := 0.43
const MAX_REACH := UPPER_ARM + FOREARM - 0.008
const SHOULDER_HOME := Vector3(1.94, 1.35, -0.18)
const LEAN_REACH := 0.23
var shoulder := SHOULDER_HOME
var elbow := Vector3(1.95, 1.05, -0.40)
var wrist := Vector3(1.73, 0.88, 0.02)
var torso := SHOULDER_HOME
var velocity := Vector3.ZERO
var extension := 0.0
var wrist_bend := 0.0
var _step_velocity := Vector3.ZERO


func advance(center: Vector3, pose: Basis, dt: float, speed: float, acceleration: float) -> void:
	if dt <= 0.0:
		return
	var grip := center - pose.y * GameConstants.PADDLE_BLADE_OFFSET
	# The lower x bound lets the invisible torso lean in for a short net-cord
	# ball; the arm reach and pose-floor checks keep the blade legal.
	var target := Vector3(clampf(grip.x + 0.34, 0.45, 2.82),
			clampf(grip.y + 0.33, 1.25, 1.65), clampf(grip.z - 0.12, -0.95, 0.95))
	var limit_speed := minf(speed * 0.72, 5.8)
	var limit_acceleration := minf(acceleration * 0.48, 120.0)
	var wanted := (target - torso) * 100.0 - velocity * 20.0
	var next_v := (velocity + wanted.limit_length(limit_acceleration) * dt).limit_length(limit_speed)
	var displacement := (velocity + next_v) * (0.5 * dt)
	var step_v := displacement / dt
	step_v = _step_velocity + (step_v - _step_velocity).limit_length(limit_acceleration * dt)
	torso += step_v.limit_length(limit_speed) * dt
	_step_velocity = step_v
	velocity = next_v
	# Torso lean supplies the last reach without translating the feet instantly.
	var lean := (grip - torso).limit_length(LEAN_REACH)
	shoulder = torso + lean


func constrain_center(center: Vector3, pose: Basis) -> Vector3:
	var grip := center - pose.y * GameConstants.PADDLE_BLADE_OFFSET
	return shoulder + (grip - shoulder).limit_length(MAX_REACH) + pose.y * GameConstants.PADDLE_BLADE_OFFSET


func preparation_basis(center: Vector3, pose: Basis) -> Basis:
	# Limit extreme wrist folding while preserving the physical rubber normal.
	var grip := center - pose.y * GameConstants.PADDLE_BLADE_OFFSET
	var forward := (grip - shoulder).normalized()
	var tangent := forward - pose.z * forward.dot(pose.z)
	if tangent.length_squared() < 0.0001 or pose.y.dot(forward) > -0.55:
		return pose
	tangent = tangent.normalized()
	var turn := pose.y.signed_angle_to(tangent, pose.z)
	return Basis(pose.z, clampf(turn, -0.14, 0.14)) * pose


func solve_joints(center: Vector3, pose: Basis) -> void:
	wrist = center - pose.y * GameConstants.PADDLE_BLADE_OFFSET
	# Resolve the lean against the achieved wrist, not a future contact target.
	shoulder = torso + (wrist - torso).limit_length(LEAN_REACH)
	var arm := wrist - shoulder
	var distance := clampf(arm.length(), 0.10, MAX_REACH)
	var axis := arm.normalized() if arm.length_squared() > 0.00001 else Vector3.DOWN
	# Analytic two-bone IK with an outward/downward elbow pole; no iterative solver.
	var pole := Vector3(0.12, -0.70, -0.65)
	pole = pole - axis * pole.dot(axis)
	if pole.length_squared() < 0.00001:
		pole = axis.cross(Vector3.RIGHT)
	pole = pole.normalized()
	var along := (UPPER_ARM * UPPER_ARM - FOREARM * FOREARM + distance * distance) / (2.0 * distance)
	var height := sqrt(maxf(0.0, UPPER_ARM * UPPER_ARM - along * along))
	elbow = shoulder + axis * along + pole * height
	extension = arm.length() / MAX_REACH
	wrist_bend = acos(clampf(pose.y.dot((wrist - elbow).normalized()), -1.0, 1.0))


func pressure(center: Vector3, pose: Basis, seconds: float, paddle_center: Vector3, speed: float) -> float:
	var grip := center - pose.y * GameConstants.PADDLE_BLADE_OFFSET
	var stretch := smoothstep(0.62, 1.03, grip.distance_to(shoulder) / MAX_REACH)
	var hurry := smoothstep(0.55, 1.20, paddle_center.distance_to(center) / maxf(speed * seconds, 0.04))
	var unsettled := clampf(velocity.length() / maxf(speed * 0.72, 0.1), 0.0, 1.0)
	return clampf(stretch * 0.45 + hurry * 0.45 + unsettled * 0.10, 0.0, 1.0)
