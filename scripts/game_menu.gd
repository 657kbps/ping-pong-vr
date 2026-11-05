class_name GameMenu
extends Node3D

signal start_requested(games_to_win: int, hand_name: String)

const MENU_POSITION := Vector3(-0.85, 1.30, 0.0)
const PLAYER_FACING_BASIS := Basis(Vector3.BACK, Vector3.UP, Vector3.LEFT)
const PANEL_SIZE := Vector2(1.20, 1.00)
const HIT_PLANE_Z := 0.026
const MAX_RAY_DISTANCE := 4.5
const DIFFICULTY_NAMES := AIPlayer.DIFFICULTY_NAMES
const MATCH_NAMES := ["一局一胜", "五局三胜", "七局四胜"]
const MATCH_WINS := [1, 3, 4]
const HAND_NAMES := ["left", "right"]
const HAND_LABELS := ["左手", "右手"]
const GREEN := Color(0.10, 0.23, 0.17)
const CREAM := Color(0.94, 0.90, 0.80)
const HOVER := Color(0.42, 0.56, 0.36)
const START_BUTTON := 6
const UI_FONT = preload("res://assets/fonts/NotoSansCJKsc-Regular.otf")

# These values are intentionally independent from the active game. Changing
# an option applies it only when main handles start_requested.
var difficulty_level: int = 2:
	set(value):
		difficulty_level = clampi(value, 1, DIFFICULTY_NAMES.size())
		_refresh_options()
var games_to_win: int = 1:
	set(value):
		games_to_win = value if value in MATCH_WINS else 1
		_refresh_options()
var hand_name: String = "right":
	set(value):
		hand_name = value if value in HAND_NAMES else "right"
		_refresh_options()

var _human: HumanPlayer
var _font: Font
var _title: Label3D
var _start_label: Label3D
var _option_labels: Array[Label3D] = []
var _buttons: Array[Dictionary] = []
var _rays: Array[MeshInstance3D] = []
var _dots: Array[MeshInstance3D] = []
var _hovered: Array[int] = [-1, -1]
var _pressed_last: Array[bool] = [true, true]
var _release_armed: Array[bool] = [false, false]
var _menu_open := false
var _restarting := false


func _ready() -> void:
	# Positive local Z faces -X and tilts upward toward the player's eyes.
	transform = Transform3D(PLAYER_FACING_BASIS * Basis(Vector3.RIGHT, deg_to_rad(-12.0)), MENU_POSITION)
	_build_menu()
	_build_pointers()
	_refresh_options()
	visible = _menu_open


func configure(human: HumanPlayer) -> void:
	_human = human


func show_menu(restarting: bool = false) -> void:
	_restarting = restarting
	_menu_open = true
	visible = true
	# A controller may already be holding trigger/grip when the menu opens.
	# Each tracked hand must first report a release before it can click.
	_pressed_last = [true, true]
	_release_armed = [false, false]
	_hovered = [-1, -1]
	_refresh_options()
	_refresh_hover()


func hide_menu() -> void:
	_menu_open = false
	visible = false
	_hovered = [-1, -1]
	_refresh_hover()
	for ray in _rays:
		ray.visible = false
	for dot in _dots:
		dot.visible = false


func is_menu_visible() -> bool:
	return _menu_open and visible


func get_difficulty_level() -> int:
	return difficulty_level


func get_games_to_win() -> int:
	return games_to_win


func get_hand_name() -> String:
	return hand_name


func get_option_values() -> Dictionary:
	return {"difficulty_level": difficulty_level, "games_to_win": games_to_win, "hand_name": hand_name}


func cycle_option(row: int, direction: int) -> void:
	var step := signi(direction)
	match row:
		0:
			difficulty_level = wrapi(difficulty_level - 1 + step, 0, DIFFICULTY_NAMES.size()) + 1
		1:
			var index := MATCH_WINS.find(games_to_win)
			games_to_win = MATCH_WINS[wrapi(index + step, 0, MATCH_WINS.size())]
		2:
			var index := HAND_NAMES.find(hand_name)
			hand_name = HAND_NAMES[wrapi(index + step, 0, HAND_NAMES.size())]


# Pure geometry hit testing also makes the menu testable without XR tracking.
# Returned local_point uses the panel's X/Y coordinates (Y points upward).
func intersect_ray(world_origin: Vector3, world_direction: Vector3) -> Dictionary:
	if world_direction.length_squared() < 0.000001:
		return {}
	var direction := world_direction.normalized()
	var inverse := global_transform.affine_inverse()
	var local_origin := inverse * world_origin
	var local_direction := inverse.basis * direction
	# Only the readable face accepts clicks, and parallel rays cannot hit it.
	if local_origin.z <= HIT_PLANE_Z or local_direction.z >= -0.00001:
		return {}
	var distance := (HIT_PLANE_Z - local_origin.z) / local_direction.z
	if distance < 0.0 or distance > MAX_RAY_DISTANCE:
		return {}
	var local_hit := local_origin + local_direction * distance
	if absf(local_hit.x) > PANEL_SIZE.x * 0.5 or absf(local_hit.y) > PANEL_SIZE.y * 0.5:
		return {}
	var point := Vector2(local_hit.x, local_hit.y)
	return {"world_point": world_origin + direction * distance,
		"local_point": point, "distance": distance, "button": get_button_at(point)}


func get_button_at(local_point: Vector2) -> int:
	for index in range(_buttons.size()):
		var bounds: Rect2 = _buttons[index]["bounds"]
		if bounds.has_point(local_point):
			return index
	return -1


func _process(_delta: float) -> void:
	if not is_menu_visible() or not is_instance_valid(_human):
		return
	var aims: Array[XRController3D] = [_human.left_aim, _human.right_aim]
	var controllers: Array[XRController3D] = [_human.left_controller, _human.right_controller]
	var activated := false
	for hand in range(2):
		var aim := aims[hand]
		var controller := controllers[hand]
		if not is_instance_valid(aim) or not is_instance_valid(controller) \
				or not aim.get_is_active() or not controller.get_is_active():
			_hide_pointer(hand)
			_release_armed[hand] = false
			_pressed_last[hand] = true
			continue
		var origin := aim.global_position
		var direction := -aim.global_basis.z.normalized()
		var hit := intersect_ray(origin, direction)
		_hovered[hand] = int(hit.get("button", -1))
		_update_pointer(hand, origin, direction, hit)
		var pressed := _selection_pressed(controller, _pressed_last[hand])
		if not pressed:
			_release_armed[hand] = true
		var press_edge := pressed and not _pressed_last[hand] and _release_armed[hand]
		_pressed_last[hand] = pressed
		if press_edge and _hovered[hand] >= 0 and not activated:
			activated = true
			_activate_button(_hovered[hand])
			# hide_menu happens before emitting start_requested. Stop immediately
			# so a second hand cannot also start/restart in this frame.
			if not is_menu_visible():
				return
	_refresh_hover()


func _selection_pressed(controller: XRController3D, was_pressed: bool) -> bool:
	# Hysteresis prevents analogue trigger noise from generating extra edges.
	var threshold := 0.35 if was_pressed else 0.65
	return controller.get_float("trigger") > threshold \
		or controller.get_float("grip") > threshold \
		or controller.is_button_pressed("trigger_click") \
		or controller.is_button_pressed("grip_click")


func _activate_button(index: int) -> void:
	if index < 0 or index >= _buttons.size():
		return
	if index == START_BUTTON:
		# Main must block serving until controller release before unpausing the
		# human. Emitting synchronously lets it do so in this very input frame.
		hide_menu()
		start_requested.emit(games_to_win, hand_name)
	else:
		cycle_option(index >> 1, -1 if index % 2 == 0 else 1)


func _refresh_options() -> void:
	if _option_labels.size() != 3:
		return
	_option_labels[0].text = DIFFICULTY_NAMES[difficulty_level - 1]
	_option_labels[1].text = MATCH_NAMES[MATCH_WINS.find(games_to_win)]
	_option_labels[2].text = HAND_LABELS[HAND_NAMES.find(hand_name)]
	_title.text = "暂停 · 游戏设置" if _restarting else "游戏设置"
	_start_label.text = "重新开始" if _restarting else "开始游戏"


func _build_menu() -> void:
	_font = UI_FONT
	_add_box("Frame", Vector3(1.22, 1.02, 0.026), Vector3(0.0, 0.0, -0.028), Color(0.52, 0.43, 0.29))
	_add_box("Panel", Vector3(PANEL_SIZE.x, PANEL_SIZE.y, 0.024), Vector3(0.0, 0.0, -0.012), CREAM)
	_title = _add_label("游戏设置", Vector2(0.0, 0.365), 35, GREEN)
	var row_names := ["AI 级别", "赛制", "常用手"]
	for row in range(3):
		var row_y := 0.17 - float(row) * 0.17
		_add_label(row_names[row], Vector2(-0.43, row_y), 25, GREEN)
		_add_button("Previous%d" % row, Vector2(-0.22, row_y), Vector2(0.10, 0.11), "<")
		_option_labels.append(_add_label("", Vector2(0.11, row_y), 31, GREEN))
		_add_button("Next%d" % row, Vector2(0.44, row_y), Vector2(0.10, 0.11), ">")
	_start_label = _add_button("Start", Vector2(0.0, -0.345), Vector2(0.92, 0.115), "开始游戏")
	_add_label("左右手指向 · 扳机或握键确认", Vector2(0.0, -0.445), 20, GREEN)


func _add_button(node_name: String, center: Vector2, size: Vector2, caption: String) -> Label3D:
	var mesh := _add_box(node_name, Vector3(size.x, size.y, 0.018),
			Vector3(center.x, center.y, 0.012), GREEN)
	var label := _add_label(caption, center, 29, CREAM)
	label.position.z = 0.028
	_buttons.append({"bounds": Rect2(center - size * 0.5, size),
		"material": mesh.material_override})
	return label


func _add_box(node_name: String, size: Vector3, at: Vector3, color: Color) -> MeshInstance3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = 0.95
	# UI remains legible through the hall's baked and dynamic lighting mix.
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	var box := BoxMesh.new()
	box.size = size
	var mesh := MeshInstance3D.new()
	mesh.name = node_name
	mesh.mesh = box
	mesh.material_override = material
	mesh.position = at
	mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mesh)
	return mesh


func _add_label(caption: String, at: Vector2, size: int, color: Color) -> Label3D:
	var label := Label3D.new()
	label.text = caption
	label.font = _font
	label.font_size = size
	label.pixel_size = 0.0018
	label.modulate = color
	label.position = Vector3(at.x, at.y, 0.026)
	label.outline_size = 0
	# Alpha-blended 3D text is unreliable on PICO's Adreno Vulkan stack.
	# Alpha scissoring keeps the glyphs in the opaque pass and is stable in XR.
	label.alpha_cut = Label3D.ALPHA_CUT_DISABLED
	label.render_priority = 2
	label.double_sided = true
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	add_child(label)
	return label


func _build_pointers() -> void:
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = Color(0.76, 0.62, 0.31)
	for hand in range(2):
		# Top-level roots keep pointer geometry in world space while still
		# inheriting this menu's visibility, without physics bodies or addons.
		var pointer := Node3D.new()
		pointer.name = "LeftPointer" if hand == 0 else "RightPointer"
		pointer.top_level = true
		add_child(pointer)
		var cylinder := CylinderMesh.new()
		cylinder.top_radius = 0.0015
		cylinder.bottom_radius = 0.0015
		cylinder.height = 1.0
		cylinder.radial_segments = 6
		var ray := MeshInstance3D.new()
		ray.name = "Ray"
		ray.mesh = cylinder
		ray.material_override = material
		ray.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		pointer.add_child(ray)
		ray.visible = false
		_rays.append(ray)
		var sphere := SphereMesh.new()
		sphere.radius = 0.007
		sphere.height = 0.014
		sphere.radial_segments = 12
		sphere.rings = 6
		var dot := MeshInstance3D.new()
		dot.name = "HitPoint"
		dot.mesh = sphere
		dot.material_override = material
		dot.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		pointer.add_child(dot)
		dot.visible = false
		_dots.append(dot)


func _hide_pointer(hand: int) -> void:
	_hovered[hand] = -1
	_rays[hand].visible = false
	_dots[hand].visible = false


func _update_pointer(hand: int, origin: Vector3, direction: Vector3, hit: Dictionary) -> void:
	var distance := float(hit.get("distance", 2.3))
	var ray := _rays[hand]
	ray.visible = true
	ray.global_transform = Transform3D(Basis(Quaternion(Vector3.UP, direction)),
			origin + direction * distance * 0.5)
	ray.scale = Vector3(1.0, maxf(distance, 0.001), 1.0)
	var dot := _dots[hand]
	dot.visible = not hit.is_empty()
	if dot.visible:
		# Pull the dot slightly toward the controller to avoid Z-fighting.
		dot.global_position = hit["world_point"] - direction * 0.004
		dot.scale = Vector3.ONE * (1.25 if _hovered[hand] >= 0 else 0.85)


func _refresh_hover() -> void:
	for index in range(_buttons.size()):
		var material: StandardMaterial3D = _buttons[index]["material"]
		material.albedo_color = HOVER if index in _hovered else GREEN
