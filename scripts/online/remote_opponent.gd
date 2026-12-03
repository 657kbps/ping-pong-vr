class_name RemoteOpponent
extends Node3D

# Visual-only opponent. It intentionally owns no ball collision authority:
# the remote player's own client reports hits and the ball's paddle list only
# ever contains the local paddle.
#
# Paddle poses arrive at 90 Hz while the headset renders at 90 Hz. Applying
# each packet directly made the remote paddle step 5-70 mm per display frame
# (most visible while the AI lifted into its serve pose). Render the newest
# target through a short interpolation window instead; the remote paddle is
# presentation-only, so a couple of packets of latency removes the visible
# stroboscopic steps without affecting gameplay.

const POSE_SNAP_DISTANCE := 0.65
# Paddle poses are replicated at 90 Hz. Render them through a three-packet
# interpolation window so 10 ms arrival jitter does not turn into visible
# stroboscopic steps, then extrapolate briefly across a lost packet.
const DEFAULT_PACKET_INTERVAL := 1.0 / 90.0
# Three packets of presentation latency. A stable window is deliberately not
# derived from each measured arrival interval: doing that makes the playback
# speed follow the network jitter itself and reads as visible stepping.
const INTERPOLATION_DELAY := DEFAULT_PACKET_INTERVAL * 3.0
const MIN_PACKET_INTERVAL := 1.0 / 240.0
const MAX_PACKET_INTERVAL := 0.10
const MAX_EXTRAPOLATION := 0.080

var paddle: Paddle
var visible_state := false
var last_pose := Transform3D.IDENTITY
var last_linear := Vector3.ZERO
var last_angular := Vector3.ZERO
var has_pose := false

var _visual_pose := Transform3D.IDENTITY
var _from_pose := Transform3D.IDENTITY
var _target_pose := Transform3D.IDENTITY
var _interp_elapsed := 0.0
var _interp_duration := INTERPOLATION_DELAY
var _extrapolate_elapsed := 0.0
var _last_pose_us := 0
var _has_visual := false

# Paddle presentation diagnostics: first pose, teleports, and a 0.5 s summary.
# Pose packets arrive at 90 Hz, so per-packet logging would swamp the log.
var debug_logger: Node = null
var _diag_enabled := OnlineSecurity.diag_enabled()
var _diag_accum := 0.0
var _diag_pose_packets := 0
var _diag_last_interval_ms := 0.0
var _diag_last_interp_ms := 0.0
var _diag_last_error := 0.0


func _diag(tag: String, detail: String) -> void:
	if not _diag_enabled:
		return
	print("REMOTE_DIAG ", tag, " | ", detail)
	if debug_logger != null and debug_logger.has_method("log_external"):
		debug_logger.log_external("REMOTE_" + tag, detail)


func _state_text() -> String:
	return "visible_state=%s has_pose=%s has_visual=%s paddle_visible=%s pos=%s target=%s visual=%s last_linear=%s last_angular=%s interp_ms=%.2f extrap_ms=%.2f" % [
		visible_state, has_pose, _has_visual, paddle != null and paddle.visible,
		last_pose.origin, _target_pose.origin, _visual_pose.origin,
		last_linear, last_angular, _interp_duration * 1000.0, _extrapolate_elapsed * 1000.0]


func _ready() -> void:
	paddle = Paddle.new()
	paddle.name = "RemotePaddle"
	paddle.setup(GameConstants.SIDE_AI, "remote")
	add_child(paddle)
	paddle.freeze = true
	paddle.collision_enabled = false
	paddle.visible = false
	last_pose = Transform3D.IDENTITY


func set_visible_state(value: bool) -> void:
	_diag("VISIBLE_STATE", "value=%s %s" % [value, _state_text()])
	visible_state = value
	if not value:
		# A hidden proxy must not reveal an old pose when the peer reconnects or
		# a new match starts; wait for the first packet of the new session.
		has_pose = false
		_has_visual = false
		_last_pose_us = 0
	if paddle != null:
		# Do not show the placeholder pose before the first real packet; that
		# first reveal looked like a paddle teleport.
		paddle.visible = value and has_pose
		paddle.collision_enabled = false
		paddle.freeze = true


func set_paused(value: bool) -> void:
	_diag("PAUSED", "value=%s %s" % [value, _state_text()])
	if paddle != null:
		paddle.freeze = true
		paddle.collision_enabled = false
		if value:
			paddle.visible = false
		else:
			paddle.visible = visible_state and has_pose


func apply_pose(pose: Transform3D, linear: Vector3 = Vector3.ZERO,
		angular: Vector3 = Vector3.ZERO) -> void:
	_diag_pose_packets += 1
	var previous_target := last_pose
	var had_target := has_pose
	last_pose = pose
	last_linear = linear
	last_angular = angular
	has_pose = true
	if paddle == null:
		return
	paddle.global_transform = pose

	var now := Time.get_ticks_usec()
	var packet_interval := DEFAULT_PACKET_INTERVAL
	if _last_pose_us > 0:
		packet_interval = clampf(float(now - _last_pose_us) / 1_000_000.0,
				MIN_PACKET_INTERVAL, MAX_PACKET_INTERVAL)
	_last_pose_us = now
	var teleport := not _has_visual or (had_target
			and previous_target.origin.distance_to(pose.origin) > POSE_SNAP_DISTANCE)
	_diag_last_interval_ms = packet_interval * 1000.0
	_diag_last_interp_ms = _interp_duration * 1000.0
	if teleport:
		_diag("POSE_TELEPORT", "distance=%.3f first=%s %s" % [
			previous_target.origin.distance_to(pose.origin) if had_target else -1.0,
			not had_target, _state_text()])
		_visual_pose = pose
		_from_pose = pose
		_target_pose = pose
		_interp_elapsed = INTERPOLATION_DELAY
		_interp_duration = INTERPOLATION_DELAY
		_extrapolate_elapsed = 0.0
		_has_visual = true
		paddle.update_visual_transform(_visual_pose)
	else:
		_from_pose = _visual_pose
		_target_pose = pose
		_interp_elapsed = 0.0
		# Keep a stable three-packet window; using each measured arrival interval
		# directly makes the playback speed follow the jitter itself.
		_interp_duration = INTERPOLATION_DELAY
		_extrapolate_elapsed = 0.0
	if visible_state:
		paddle.visible = true


func _process(delta: float) -> void:
	if _diag_enabled:
		_diag_accum += delta
		if _diag_accum >= 0.5:
			_diag_accum = 0.0
			_diag_last_error = _visual_pose.origin.distance_to(_target_pose.origin)
			_diag("POSE_STATS", "packets=%d packet_interval_ms=%.1f interp_ms=%.1f visual_error=%.4f extrapolating=%s %s" % [
				_diag_pose_packets, _diag_last_interval_ms, _diag_last_interp_ms,
				_diag_last_error, _extrapolate_elapsed > 0.0, _state_text()])
			_diag_pose_packets = 0
	if paddle == null or not _has_visual or not paddle.visible:
		return
	if _interp_elapsed < _interp_duration:
		_interp_elapsed = minf(_interp_elapsed + delta, _interp_duration)
		var weight := _interp_elapsed / maxf(_interp_duration, 0.0001)
		_visual_pose = _from_pose.interpolate_with(_target_pose, weight)
		paddle.update_visual_transform(_visual_pose)
		return
	# A dropped packet should coast with the last known velocity for a short
	# bounded interval instead of freezing until the next sample arrives.
	if _extrapolate_elapsed < MAX_EXTRAPOLATION and last_linear.length_squared() > 0.0001:
		_extrapolate_elapsed = minf(_extrapolate_elapsed + delta, MAX_EXTRAPOLATION)
		_visual_pose.origin += last_linear.limit_length(10.0) * delta
		paddle.update_visual_transform(_visual_pose)


func get_pose() -> Transform3D:
	return last_pose


func get_visual_pose() -> Transform3D:
	return _visual_pose
