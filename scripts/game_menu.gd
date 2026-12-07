class_name GameMenu
extends Node3D

signal start_requested(games_to_win: int, hand_name: String)
signal quit_requested
signal menu_visibility_changed(is_open: bool)

const MENU_POSITION := Vector3(-0.85, 1.30, 0.0)
const MENU_SCALE := 0.86
const PLAYER_FACING_BASIS := Basis(Vector3.BACK, Vector3.UP, Vector3.LEFT)
const PANEL_SIZE := Vector2(1.20, 1.10)
const CONTENT_HALF_WIDTH := 0.46
const OPTION_BUTTON_DIAMETER := 0.09
const OPTION_CAPSULE_PADDING := 0.0125
const OPTION_CAPSULE_HEIGHT := 0.115
const OPTION_CONTROL_CENTER := 0.11
const OPTION_CONTROL_WIDTH := 0.70
# Every control on the menu lives on exactly one physical plane. Paint order is
# expressed only through material render_priority; Z offsets are forbidden
# because they create visible parallax and make the flat menu look layered.
const HIT_PLANE_Z := 0.0
const DRAW_ORDER_PANEL := 0
const DRAW_ORDER_TRACK := 10
const DRAW_ORDER_CONTROL := 20
const DRAW_ORDER_LABEL := 100
const DRAW_ORDER_ICON := 110
const MAX_RAY_DISTANCE := 4.5
const DIFFICULTY_KEYS := AIPlayer.DIFFICULTY_KEYS
const MATCH_KEYS := ["match.bo1", "match.bo5", "match.bo7"]
const MATCH_WINS := [1, 3, 4]
const HAND_NAMES := ["left", "right"]
const HAND_KEYS := ["hand.left", "hand.right"]
const START_BUTTON := 6
const QUIT_BUTTON := 7

# Meta Horizon-style palette: neutral gray panels and flat controls, white
# type, muted secondary labels, and blue only as the hover/selected accent.
const COLOR_PANEL := Color(0.18, 0.185, 0.20)
const COLOR_SURFACE := Color(0.28, 0.285, 0.30)
const COLOR_SURFACE_DIM := Color(0.225, 0.23, 0.245)
const COLOR_SURFACE_HOVER := Color(0.20, 0.50, 1.0)
const COLOR_ACCENT := Color(0.145, 0.42, 0.92)
const COLOR_ACCENT_HOVER := Color(0.30, 0.60, 1.0)
const COLOR_TEXT := Color(0.945, 0.957, 0.973)
const COLOR_TEXT_MUTED := Color(0.68, 0.70, 0.73)
const FLAT_UI_SHADER = preload("res://shaders/flat_ui_rect.gdshader")
const UI_FONT = preload("res://assets/fonts/NotoSansCJKsc-Regular.otf")

# These values are intentionally independent from the active game. Changing
# an option applies it only when main handles start_requested.
var difficulty_level: int = 2:
	set(value):
		difficulty_level = clampi(value, 1, DIFFICULTY_KEYS.size())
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
var _menu_open := false
var _restarting := false

var _single_page: Node3D
var _buttons: Array = []
var _rays: Array[MeshInstance3D] = []
var _dots: Array[MeshInstance3D] = []
var _hovered: Array[int] = [-1, -1]
var _hover_applied: Array[int] = [-1, -1]
var _pressed_last: Array[bool] = [true, true]
var _release_armed: Array[bool] = [false, false]
# Cache the tracked controllers: rebuilding these arrays every rendered menu
# frame is unnecessary and the references only change when the hand changes.
var _aims: Array[XRController3D] = []
var _controllers: Array[XRController3D] = []

var _title: Label3D
var _start_label: Label3D
var _option_labels: Array[Label3D] = []
var _arrow_left_texture: ImageTexture
var _arrow_right_texture: ImageTexture
var _localized_labels: Array = []
var _localized_buttons: Array = []


func _ready() -> void:
	# Positive local Z faces -X and tilts upward toward the player's eyes.
	transform = Transform3D(PLAYER_FACING_BASIS * Basis(Vector3.RIGHT, deg_to_rad(-12.0)), MENU_POSITION)
	scale = Vector3.ONE * MENU_SCALE
	_build_menu()
	_build_pointers()
	_refresh_options()
	visible = _menu_open


func configure(human: HumanPlayer) -> void:
	_human = human
	_aims.clear()
	_controllers.clear()


func _cache_hand_nodes() -> void:
	if not is_instance_valid(_human):
		return
	if _aims.is_empty() and is_instance_valid(_human.left_aim) \
			and is_instance_valid(_human.right_aim):
		_aims = [_human.left_aim, _human.right_aim]
		_controllers = [_human.left_controller, _human.right_controller]


func refresh_locale() -> void:
	for entry in _localized_labels:
		var label: Label3D = entry["label"]
		if is_instance_valid(label):
			label.text = I18n.t(entry["key"])
	for button in _localized_buttons:
		var key := str(button.get("caption_key", ""))
		if not key.is_empty():
			var translated := I18n.t(key)
			button["caption"] = translated
			var label: Label3D = button.get("label")
			if is_instance_valid(label):
				label.text = translated
	_refresh_options()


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
	menu_visibility_changed.emit(true)


func hide_menu() -> void:
	_menu_open = false
	visible = false
	_hovered = [-1, -1]
	_refresh_hover()
	for ray in _rays:
		ray.visible = false
	for dot in _dots:
		dot.visible = false
	menu_visibility_changed.emit(false)


func is_menu_visible() -> bool:
	return _menu_open and visible


func get_difficulty_level() -> int:
	return difficulty_level


func get_games_to_win() -> int:
	return games_to_win


func get_hand_name() -> String:
	return hand_name


func get_option_values() -> Dictionary:
	return {"difficulty_level": difficulty_level, "games_to_win": games_to_win,
		"hand_name": hand_name}


func cycle_option(row: int, direction: int) -> void:
	var step := signi(direction)
	match row:
		0:
			difficulty_level = wrapi(difficulty_level - 1 + step, 0, DIFFICULTY_KEYS.size()) + 1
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
	# The menu is scaled down; convert the hit back to world space so the
	# pointer dot/beam lands exactly on the panel instead of overshooting.
	var world_point := global_transform * local_hit
	return {"world_point": world_point,
		"local_point": point, "distance": world_origin.distance_to(world_point),
		"button": get_button_at(point)}


func get_button_at(local_point: Vector2) -> int:
	for index in range(_buttons.size()):
		var bounds: Rect2 = _buttons[index]["bounds"]
		if bounds.has_point(local_point):
			return index
	return -1


func _process(_delta: float) -> void:
	if not is_menu_visible():
		return
	_cache_hand_nodes()
	if _aims.size() != 2:
		return
	var activated := false
	for hand in range(2):
		var aim: XRController3D = _aims[hand]
		var controller: XRController3D = _controllers[hand]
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
	if _hovered != _hover_applied:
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
	var button: Dictionary = _buttons[index]
	var action := str(button.get("action", ""))
	match action:
		"single_start":
			# Main must block serving until controller release before unpausing
			# the human. Emitting synchronously lets it do so in this input frame.
			hide_menu()
			start_requested.emit(games_to_win, hand_name)
		"quit":
			hide_menu()
			quit_requested.emit()
		"cycle_option":
			cycle_option(int(button.get("row", 0)), int(button.get("direction", 1)))


func _refresh_options() -> void:
	if _option_labels.size() != 3:
		return
	_option_labels[0].text = I18n.t(DIFFICULTY_KEYS[difficulty_level - 1])
	_option_labels[1].text = I18n.t(MATCH_KEYS[MATCH_WINS.find(games_to_win)])
	_option_labels[2].text = I18n.t(HAND_KEYS[HAND_NAMES.find(hand_name)])
	if _title != null:
		_title.text = I18n.t("menu.single_title_paused") if _restarting else I18n.t("menu.single_title")
	if _start_label != null:
		var start_text := I18n.t("menu.restart") if _restarting else I18n.t("menu.start")
		_start_label.text = start_text
		if START_BUTTON < _buttons.size():
			_buttons[START_BUTTON]["caption"] = start_text


func _build_menu() -> void:
	_font = UI_FONT
	_single_page = Node3D.new()
	_single_page.name = "SinglePage"
	add_child(_single_page)
	_buttons.clear()
	_add_rounded_rect(_single_page, "SinglePanel", Vector2.ZERO, PANEL_SIZE, COLOR_PANEL,
			0.035, DRAW_ORDER_PANEL)
	_title = _add_label(_single_page, I18n.t("menu.single_title"), Vector2(0.0, 0.39), 31, COLOR_TEXT)
	var row_keys := ["menu.row_ai_level", "menu.row_match_format", "menu.row_hand"]
	for row in range(3):
		var row_y := 0.21 - float(row) * 0.145
		_add_rounded_rect(_single_page, "OptionRow%d" % row, Vector2(OPTION_CONTROL_CENTER, row_y),
				Vector2(OPTION_CONTROL_WIDTH, OPTION_CAPSULE_HEIGHT), COLOR_SURFACE_DIM,
				OPTION_CAPSULE_HEIGHT * 0.5, DRAW_ORDER_TRACK)
		_add_label(_single_page, I18n.t(row_keys[row]), Vector2(-CONTENT_HALF_WIDTH, row_y), 19,
				COLOR_TEXT_MUTED, HORIZONTAL_ALIGNMENT_LEFT, row_keys[row])
		_add_icon_button(_single_page, _buttons, "Previous%d" % row, Vector2(-0.1825, row_y),
				OPTION_BUTTON_DIAMETER, "cycle_option", -1, row, -1)
		_option_labels.append(_add_label(_single_page, "", Vector2(OPTION_CONTROL_CENTER, row_y), 26,
				COLOR_TEXT))
		_add_icon_button(_single_page, _buttons, "Next%d" % row, Vector2(0.4025, row_y),
				OPTION_BUTTON_DIAMETER, "cycle_option", 1, row, 1)
	_start_label = _add_button(_single_page, _buttons, "Start", Vector2(0.0, -0.265),
			Vector2(0.92, 0.105), I18n.t("menu.start"), 25, "single_start", -1, 0,
			COLOR_ACCENT, COLOR_ACCENT_HOVER)
	_add_button(_single_page, _buttons, "QuitGame", Vector2(0.0, -0.405),
			Vector2(0.92, 0.095), I18n.t("menu.mode_quit"), 22, "quit", -1, 0,
			COLOR_SURFACE, COLOR_SURFACE_HOVER, -1.0, "menu.mode_quit")


func _add_button(parent: Node3D, buttons: Array, node_name: String, center: Vector2,
		size: Vector2, caption: String, font_size: int = 20, action: String = "",
		row: int = -1, direction: int = 0,
		base_color: Color = COLOR_SURFACE, hover_color: Color = COLOR_SURFACE_HOVER,
		radius: float = -1.0, caption_key: String = "") -> Label3D:
	var corner_radius := minf(size.y * 0.28, 0.022) if radius < 0.0 else radius
	var mesh := _add_rounded_rect(parent, node_name, center, size, base_color,
			corner_radius, DRAW_ORDER_CONTROL)
	var label := _add_label(parent, caption, center, font_size, COLOR_TEXT)
	var button := {"bounds": Rect2(center - size * 0.5, size),
		"material": mesh.material_override, "action": action, "row": row,
		"direction": direction, "caption": caption, "node": mesh, "label": label,
		"base_color": base_color, "hover_color": hover_color}
	if not caption_key.is_empty():
		button["caption_key"] = caption_key
		_localized_buttons.append(button)
	buttons.append(button)
	return label


func _add_icon_button(parent: Node3D, buttons: Array, node_name: String, center: Vector2,
		diameter: float, action: String, icon_kind: int, row: int = -1,
		direction: int = 0) -> Label3D:
	var label := _add_button(parent, buttons, node_name, center, Vector2(diameter, diameter),
			"", 1, action, row, direction, COLOR_SURFACE, COLOR_SURFACE_HOVER,
			diameter * 0.5)
	_add_arrow_icon(parent, center, icon_kind, diameter * 0.48)
	return label


func _add_arrow_icon(parent: Node3D, center: Vector2, kind: int, icon_size: float) -> void:
	var quad := QuadMesh.new()
	quad.size = Vector2(icon_size, icon_size)
	var icon := MeshInstance3D.new()
	icon.name = "ArrowIcon"
	icon.mesh = quad
	icon.material_override = _make_icon_material(_get_arrow_texture(kind), COLOR_TEXT)
	icon.position = Vector3(center.x, center.y, 0.0)
	icon.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(icon)


func _make_icon_material(texture: Texture2D, color: Color) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_texture = texture
	material.albedo_color = color
	# Alpha blending keeps the icon in the transparent queue, where
	# render_priority can place it over the coplanar button without a Z offset.
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
	material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	material.render_priority = DRAW_ORDER_ICON
	return material


func _get_arrow_texture(kind: int) -> ImageTexture:
	var cached := _arrow_right_texture if kind > 0 else _arrow_left_texture
	if cached != null:
		return cached
	# Draw at high resolution and let mipmapped linear filtering handle the
	# final size. Rounded line caps give option chevrons a crisp silhouette.
	var texture_size := 128
	var image := Image.create(texture_size, texture_size, false, Image.FORMAT_RGBA8)
	image.fill(Color(0, 0, 0, 0))
	var strokes: Array = []
	if kind > 0:
		strokes.append(PackedVector2Array([Vector2(38, 24), Vector2(90, 64), Vector2(38, 104)]))
	else:
		strokes.append(PackedVector2Array([Vector2(90, 24), Vector2(38, 64), Vector2(90, 104)]))
	var half_width := 5.5
	for y in range(texture_size):
		for x in range(texture_size):
			var point := Vector2(x + 0.5, y + 0.5)
			var distance := INF
			for stroke in strokes:
				for index in range(stroke.size() - 1):
					distance = minf(distance, _distance_to_segment(point, stroke[index], stroke[index + 1]))
			var alpha := 1.0 - smoothstep(half_width - 0.75, half_width + 0.75, distance)
			if alpha > 0.0:
				image.set_pixel(x, y, Color(1, 1, 1, alpha))
	image.generate_mipmaps()
	var texture := ImageTexture.create_from_image(image)
	if kind > 0:
		_arrow_right_texture = texture
	else:
		_arrow_left_texture = texture
	return texture


func _distance_to_segment(point: Vector2, start: Vector2, finish: Vector2) -> float:
	var direction := finish - start
	var length_squared := maxf(direction.length_squared(), 0.0001)
	var t := clampf((point - start).dot(direction) / length_squared, 0.0, 1.0)
	return point.distance_to(start + direction * t)


func _add_rounded_rect(parent: Node3D, node_name: String, center: Vector2, size: Vector2,
		color: Color, radius: float = 0.02,
		draw_order: int = DRAW_ORDER_CONTROL) -> MeshInstance3D:
	var quad := QuadMesh.new()
	quad.size = size
	var mesh := MeshInstance3D.new()
	mesh.name = node_name
	mesh.mesh = quad
	# All page controls are exactly coplanar. Draw order is a renderer sorting
	# concern only, so it must never be encoded as a physical Z offset.
	mesh.position = Vector3(center.x, center.y, 0.0)
	var material := ShaderMaterial.new()
	material.shader = FLAT_UI_SHADER
	material.set_shader_parameter("rect_size", size)
	material.set_shader_parameter("radius", maxf(0.001, radius))
	material.set_shader_parameter("color", color)
	material.render_priority = draw_order
	mesh.material_override = material
	mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mesh)
	return mesh


func _add_label(parent: Node3D, caption: String, at: Vector2, size: int,
		color: Color, alignment: int = HORIZONTAL_ALIGNMENT_CENTER,
		loc_key: String = "") -> Label3D:
	var label := Label3D.new()
	label.text = caption
	label.font = _font
	label.font_size = size
	label.pixel_size = 0.0018
	label.modulate = color
	label.position = Vector3(at.x, at.y, 0.0)
	label.outline_size = 0
	label.alpha_cut = Label3D.ALPHA_CUT_DISABLED
	label.render_priority = DRAW_ORDER_LABEL
	label.double_sided = true
	label.horizontal_alignment = alignment as HorizontalAlignment
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	parent.add_child(label)
	if not loc_key.is_empty():
		_localized_labels.append({"label": label, "key": loc_key})
	return label


func _build_pointers() -> void:
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = Color(0.55, 0.75, 1.0)
	for hand in range(2):
		# Top-level roots keep pointer geometry in world space while still
		# inheriting this menu's visibility, without physics bodies or addons.
		var pointer := Node3D.new()
		pointer.name = "LeftPointer" if hand == 0 else "RightPointer"
		pointer.top_level = true
		add_child(pointer)
		var cylinder := CylinderMesh.new()
		cylinder.top_radius = 0.0012
		cylinder.bottom_radius = 0.0012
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
		sphere.radius = 0.006
		sphere.height = 0.012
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
	_hover_applied = _hovered.duplicate()
	for index in range(_buttons.size()):
		var button: Dictionary = _buttons[index]
		var material: ShaderMaterial = button["material"]
		var color: Color = button.get("hover_color", COLOR_SURFACE_HOVER) \
				if index in _hovered else button.get("base_color", COLOR_SURFACE)
		material.set_shader_parameter("color", color)
