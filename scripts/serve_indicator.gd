extends Node3D

# Standalone world-space serve cue. Keep this a sibling of the ball, never its
# child: the orbit plane and text must not inherit the ball's spin.
const RING_COUNT := 2
const MIN_RADIUS := 0.026
const MAX_RADIUS := 0.055
const CYCLE_SECONDS := 2.5
# The entrance/fade envelope brings the actual peak alpha to about 0.21.
const MAX_OPACITY := 0.25
const LABEL_HEIGHT := 0.12
const ORBIT_TILT := Vector3(0.13962634, 0.0, -0.20943951) # 8 / 0 / -12 degrees.

var _rings: Array[MeshInstance3D] = []
var _materials: Array[StandardMaterial3D] = []
var _label: Label3D
var _elapsed := 0.0
var _ball_position := Vector3.ZERO


func _init() -> void:
	visible = false
	# Global ball positions remain correct under a translated/rotated player rig.
	top_level = true


func _ready() -> void:
	_build_rings()
	_build_label()
	global_position = _ball_position
	_update_rings()
	_face_camera()


func set_active(value: bool, ball_position: Vector3) -> void:
	_ball_position = ball_position
	if is_inside_tree():
		global_position = ball_position
	if value and not visible:
		_elapsed = 0.0
		_update_rings()
	visible = value
	if value:
		_face_camera()


func _process(delta: float) -> void:
	if not is_visible_in_tree():
		return
	advance_animation(delta)
	_face_camera()


# Disable automatic processing and call this directly for deterministic previews.
func advance_animation(delta: float) -> void:
	_elapsed = fposmod(_elapsed + maxf(delta, 0.0), CYCLE_SECONDS)
	_update_rings()


func _build_rings() -> void:
	var orbit := Node3D.new()
	orbit.name = "OrbitPlane"
	orbit.rotation = ORBIT_TILT
	add_child(orbit)
	# One shared 576-triangle torus. The faint stroke is about 0.4–0.65 mm.
	var mesh := TorusMesh.new()
	mesh.inner_radius = 0.994
	mesh.outer_radius = 1.006
	mesh.rings = 48
	mesh.ring_segments = 6
	for index in range(RING_COUNT):
		var material := StandardMaterial3D.new()
		material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		material.albedo_color = Color(1.0, 1.0, 1.0, 0.0)
		material.no_depth_test = false
		var ring := MeshInstance3D.new()
		ring.name = "ServeRing%d" % (index + 1)
		ring.mesh = mesh
		ring.material_override = material
		ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		orbit.add_child(ring)
		_rings.append(ring)
		_materials.append(material)


func _build_label() -> void:
	var font: Font = preload("res://assets/fonts/NotoSansCJKsc-Regular.otf")
	_label = Label3D.new()
	_label.name = "ServeInstruction"
	_label.text = I18n.t("hud.serve_instruction")
	_label.font = font
	_label.font_size = 48
	_label.pixel_size = 0.00032
	_label.position = Vector3(0.0, LABEL_HEIGHT, 0.0)
	_label.modulate = Color.WHITE
	_label.outline_size = 3
	_label.outline_modulate = Color(0.025, 0.035, 0.03, 0.75)
	_label.no_depth_test = false
	_label.alpha_cut = Label3D.ALPHA_CUT_DISABLED
	_label.render_priority = 2
	_label.double_sided = true
	_label.shaded = false
	_label.billboard = BaseMaterial3D.BILLBOARD_DISABLED
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_label.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_label)


func refresh_locale() -> void:
	if is_instance_valid(_label):
		_label.text = I18n.t("hud.serve_instruction")


func _update_rings() -> void:
	for index in range(_rings.size()):
		var phase := fposmod(_elapsed / CYCLE_SECONDS + float(index) / float(RING_COUNT), 1.0)
		var radius := lerpf(MIN_RADIUS, MAX_RADIUS, phase)
		# A steady 0.54 mm vertical tube prevents the inner ring vanishing in VR.
		_rings[index].scale = Vector3(radius, 0.045, radius)
		# A short soft entrance and long fade avoid a flashing reset at the ball.
		var opacity := MAX_OPACITY * smoothstep(0.0, 0.12, phase) * pow(1.0 - phase, 1.25)
		_materials[index].albedo_color = Color(1.0, 1.0, 1.0, opacity)


func _face_camera() -> void:
	if not is_inside_tree() or _label == null:
		return
	var camera := get_viewport().get_camera_3d()
	if camera == null:
		return
	var offset := camera.global_position - _label.global_position
	if offset.length_squared() < 0.000001:
		return
	# CPU orientation uses the head-centre Camera3D transform. Both XR eyes see
	# the same world geometry, without eye-specific billboards or depth bypass.
	var up := Vector3.UP if absf(offset.normalized().dot(Vector3.UP)) < 0.99 else Vector3.FORWARD
	_label.look_at(camera.global_position, up, true)
