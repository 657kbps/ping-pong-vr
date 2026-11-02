class_name SoundBank
extends Node3D

# Short, mono, pre-trimmed recordings. Every collision uses a real transient;
# only score/menu cues below retain their original synthesis.
const SAMPLE_RATE := 44100
const VOICE_COUNT_3D := 12
const VOICE_COUNT_UI := 2
const MIN_IMPACT_SPEED := 0.05
const TABLE_SAMPLES := [
	preload("res://assets/audio/impacts/table_01.wav"),
	preload("res://assets/audio/impacts/table_02.wav"),
	preload("res://assets/audio/impacts/table_03.wav"),
	preload("res://assets/audio/impacts/table_04.wav"),
]
const PADDLE_SAMPLES := [
	preload("res://assets/audio/impacts/paddle_01.wav"),
	preload("res://assets/audio/impacts/paddle_02.wav"),
	preload("res://assets/audio/impacts/paddle_03.wav"),
	preload("res://assets/audio/impacts/paddle_04.wav"),
]

var _streams: Dictionary = {}
var _players_3d: Array = []
var _players_ui: Array = []
var _voice_buses: Array[StringName] = []
var _impact_bus: StringName = &""
var _voice_filters: Array[AudioEffectLowPassFilter] = []
var _last_sample: Dictionary = {}
var _next_3d := 0
var _next_ui := 0
var _rng := RandomNumberGenerator.new()


func _ready() -> void:
	_rng.randomize()
	# Import/validate recordings in CI too, but don't allocate dummy playbacks.
	if DisplayServer.get_name() == "headless":
		return
	_streams["score"] = _make_score()
	_streams["win"] = _make_win()
	_streams["lose"] = _make_lose()
	_streams["ui"] = _make_ui()
	# All impact voices share a final peak guard; UI stays on its original bus.
	_impact_bus = StringName("ImpactMix_%d" % get_instance_id())
	AudioServer.add_bus()
	var mix_index := AudioServer.bus_count - 1
	AudioServer.set_bus_name(mix_index, _impact_bus)
	AudioServer.set_bus_send(mix_index, &"Master")
	var limiter := AudioEffectHardLimiter.new()
	limiter.ceiling_db = -1.0
	AudioServer.add_bus_effect(mix_index, limiter)
	for i in range(VOICE_COUNT_3D):
		# One filter per voice: a new soft hit must not muffle a ringing hard hit.
		var bus_name := StringName("Impact_%d_%d" % [get_instance_id(), i])
		AudioServer.add_bus()
		var bus_index := AudioServer.bus_count - 1
		AudioServer.set_bus_name(bus_index, bus_name)
		AudioServer.set_bus_send(bus_index, _impact_bus)
		var low_pass := AudioEffectLowPassFilter.new()
		low_pass.resonance = 0.5
		AudioServer.add_bus_effect(bus_index, low_pass)
		_voice_buses.append(bus_name)
		_voice_filters.append(low_pass)
		var player := AudioStreamPlayer3D.new()
		player.bus = bus_name
		# Distance alone is capped at 0 dB inside one metre. Impact gain lives
		# on the voice bus, so max_db cannot flatten its near/far response.
		player.attenuation_model = AudioStreamPlayer3D.ATTENUATION_INVERSE_DISTANCE
		player.unit_size = 1.0
		player.max_distance = 32.0
		player.max_db = 0.0
		player.attenuation_filter_cutoff_hz = 18000.0
		add_child(player)
		_players_3d.append(player)
	for _i in range(VOICE_COUNT_UI):
		var player := AudioStreamPlayer.new()
		player.volume_db = -4.0
		add_child(player)
		_players_ui.append(player)


func _exit_tree() -> void:
	stop_all()
	for bus_name in _voice_buses:
		var index := AudioServer.get_bus_index(bus_name)
		if index > 0:
			AudioServer.remove_bus(index)
	_voice_buses.clear()
	_voice_filters.clear()
	var mix_index := AudioServer.get_bus_index(_impact_bus) if _impact_bus != &"" else -1
	if mix_index > 0:
		AudioServer.remove_bus(mix_index)
	_impact_bus = &""


func stop_all() -> void:
	for player in _players_3d + _players_ui:
		if is_instance_valid(player):
			player.stop()
			player.stream = null
	_streams.clear()


# impact_speed is the pre-collision relative NORMAL approach speed (m/s),
# never the outgoing ball speed or the controller's total swing speed.
static func impact_parameters(material: String, impact_speed: float) -> Dictionary:
	var speed := maxf(impact_speed, 0.0) if is_finite(impact_speed) else 0.0
	var reference := 16.0 if material == "paddle" else 9.0
	var power := clampf(log(1.0 + speed / 1.8) / log(1.0 + reference / 1.8), 0.0, 1.0)
	# Lift normal rallies without increasing pitch/brightness as if they were smashes.
	var volume := lerpf(-14.0, 12.0, sqrt(power))
	var pitch := lerpf(0.93, 1.08, power)
	var cutoff := lerpf(3200.0, 15500.0, power)
	if material == "paddle":
		# This recorded paddle transient has much less energy than a tabletop bounce.
		# Apply the same material compensation to player and AI, before distance loss.
		volume += 4.0
		# Rubber/blade contact keeps a lower body even for a hard stroke.
		pitch = lerpf(0.88, 1.01, power)
		cutoff = lerpf(2400.0, 9200.0, power)
	elif material == "table":
		# Hard tabletop contact stays brighter than rubber at the same speed.
		volume -= 2.0
		pitch = lerpf(0.99, 1.09, power)
		cutoff = lerpf(5600.0, 16500.0, power)
	elif material == "floor":
		volume -= 5.0
		pitch *= 0.86
		cutoff *= 0.68
	elif material == "net":
		volume -= 12.0
		pitch *= 0.84
		cutoff = lerpf(1200.0, 3600.0, power)
	return {"volume_db": volume, "pitch": pitch, "cutoff_hz": cutoff}


func _choose_sample(material: String) -> AudioStream:
	var bank := PADDLE_SAMPLES if material == "paddle" else TABLE_SAMPLES
	# Random round-robin excludes the immediately previous recording.
	var previous := int(_last_sample.get(material, -1))
	var index := _rng.randi_range(0, bank.size() - 2) if previous >= 0 else _rng.randi_range(0, bank.size() - 1)
	if previous >= 0 and index >= previous:
		index += 1
	_last_sample[material] = index
	return bank[index]


func play_table(world_position: Vector3, impact_speed: float) -> void:
	_play_impact("table", world_position, impact_speed)


func play_paddle(world_position: Vector3, impact_speed: float, _ai_paddle: bool) -> void:
	_play_impact("paddle", world_position, impact_speed)


func play_net(world_position: Vector3, impact_speed: float) -> void:
	_play_impact("net", world_position, impact_speed)


func play_floor(world_position: Vector3, impact_speed: float) -> void:
	_play_impact("floor", world_position, impact_speed)


func play_serve(world_position: Vector3) -> void:
	_play_impact("paddle", world_position, 2.5)


func _play_impact(material: String, world_position: Vector3, impact_speed: float) -> void:
	if not is_finite(impact_speed) or impact_speed <= MIN_IMPACT_SPEED or _players_3d.is_empty():
		return
	var parameters := impact_parameters(material, impact_speed)
	var stream := _choose_sample(material)
	var index := _next_3d % _players_3d.size()
	for i in range(_players_3d.size()):
		if not _players_3d[i].playing:
			index = i
			break
	_next_3d = index + 1
	var player: AudioStreamPlayer3D = _players_3d[index]
	player.stop()
	player.stream = stream
	player.global_position = world_position
	player.volume_db = 0.0
	AudioServer.set_bus_volume_db(AudioServer.get_bus_index(player.bus),
			float(parameters["volume_db"]) + _rng.randf_range(-0.6, 0.6))
	player.pitch_scale = float(parameters["pitch"]) * _rng.randf_range(0.978, 1.022)
	_voice_filters[index].cutoff_hz = clampf(float(parameters["cutoff_hz"]) * _rng.randf_range(0.94, 1.06), 800.0, 18000.0)
	player.play()


func play_score() -> void:
	_play_ui("score", -2.0, 1.0)


func play_win() -> void:
	_play_ui("win", -1.0, 1.0)


func play_lose() -> void:
	_play_ui("lose", -1.0, 1.0)


func play_ui_click() -> void:
	_play_ui("ui", -8.0, _rng.randf_range(0.95, 1.08))


func _play_ui(sound_name: String, volume_db: float, pitch: float) -> void:
	if not _streams.has(sound_name) or _players_ui.is_empty():
		return
	var available: AudioStreamPlayer = null
	for player in _players_ui:
		if not player.playing:
			available = player
			break
	if available == null:
		available = _players_ui[_next_ui % _players_ui.size()]
		_next_ui += 1
	available.stream = _streams[sound_name]
	available.volume_db = volume_db
	available.pitch_scale = clampf(pitch, 0.7, 1.35)
	available.play()


func _make_score() -> AudioStreamWAV:
	var length := 0.58
	var count := int(SAMPLE_RATE * length)
	var samples := PackedFloat32Array()
	samples.resize(count)
	for i in range(count):
		var t := float(i) / float(SAMPLE_RATE)
		var first_env := exp(-t * 8.0)
		var first := sin(TAU * 880.0 * t) * first_env * 0.32
		var second := 0.0
		if t > 0.14:
			var u := t - 0.14
			second = sin(TAU * 1320.0 * u) * exp(-u * 9.0) * 0.30
		samples[i] = first + second
	return _wav_from_samples(samples, 0.8)


func _make_win() -> AudioStreamWAV:
	var length := 0.92
	var count := int(SAMPLE_RATE * length)
	var samples := PackedFloat32Array()
	samples.resize(count)
	var notes := [523.25, 659.25, 783.99, 1046.50]
	var starts := [0.0, 0.11, 0.22, 0.38]
	for i in range(count):
		var t := float(i) / float(SAMPLE_RATE)
		var value := 0.0
		for n in range(notes.size()):
			var start: float = starts[n]
			if t >= start:
				var u := t - start
				value += sin(TAU * float(notes[n]) * u) * exp(-u * 4.8) * 0.20
		samples[i] = value
	return _wav_from_samples(samples, 0.85)


func _make_lose() -> AudioStreamWAV:
	var length := 0.86
	var count := int(SAMPLE_RATE * length)
	var samples := PackedFloat32Array()
	samples.resize(count)
	var notes := [392.0, 329.63, 261.63]
	var starts := [0.0, 0.14, 0.30]
	for i in range(count):
		var t := float(i) / float(SAMPLE_RATE)
		var value := 0.0
		for n in range(notes.size()):
			var start: float = starts[n]
			if t >= start:
				var u := t - start
				value += sin(TAU * float(notes[n]) * u) * exp(-u * 4.2) * 0.22
		samples[i] = value
	return _wav_from_samples(samples, 0.8)


func _make_ui() -> AudioStreamWAV:
	var length := 0.055
	var count := int(SAMPLE_RATE * length)
	var samples := PackedFloat32Array()
	samples.resize(count)
	for i in range(count):
		var t := float(i) / float(SAMPLE_RATE)
		var envelope := exp(-t * 70.0)
		samples[i] = sin(TAU * 1180.0 * t) * envelope * 0.35
	return _wav_from_samples(samples, 0.7)


func _wav_from_samples(samples: PackedFloat32Array, gain: float) -> AudioStreamWAV:
	var data := PackedByteArray()
	data.resize(samples.size() * 2)
	for i in range(samples.size()):
		# Soft saturation keeps the synthesized transients from clipping when
		# several impacts overlap in the 3D mix.
		var value := tanh(float(samples[i]) * gain * 1.25) * 0.82
		data.encode_s16(i * 2, int(clampf(value, -1.0, 1.0) * 32767.0))
	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = SAMPLE_RATE
	stream.stereo = false
	stream.data = data
	return stream
