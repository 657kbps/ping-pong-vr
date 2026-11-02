extends Node

# Headless validates imported resources, parameter curves, sample variation and no-device safety.
# Run without --headless, with --audio-driver Dummy --rendering-method mobile
# --rendering-driver d3d12 to exercise the actual 3D voice/filter/bus lifecycle.
var _checks := 0
var _failures := 0


func _ready() -> void:
	_test_recordings()
	_test_material_separation()
	_test_parameters()
	_test_variation()
	if DisplayServer.get_name() == "headless":
		_test_headless_safety()
	else:
		await _test_mixer()
		await _test_spatial_mix()
	print("AUDIO TEST RESULT: %d checks, %d failures" % [_checks, _failures])
	get_tree().quit(1 if _failures > 0 else 0)


func _check(condition: bool, message: String) -> void:
	_checks += 1
	if condition:
		print("PASS: ", message)
	else:
		_failures += 1
		printerr("FAIL: ", message)


func _test_recordings() -> void:
	_check(SoundBank.TABLE_SAMPLES.size() == 4 and SoundBank.PADDLE_SAMPLES.size() == 4,
			"table and paddle each preload four recordings")
	var hashes: Dictionary = {}
	for resource in SoundBank.TABLE_SAMPLES + SoundBank.PADDLE_SAMPLES:
		var stream := resource as AudioStreamWAV
		_check(stream != null, "%s imports as AudioStreamWAV" % resource.resource_path)
		if stream == null:
			continue
		var label := stream.resource_path.get_file()
		_check(stream.format == AudioStreamWAV.FORMAT_16_BITS and not stream.stereo,
				"%s playback resource is 16-bit mono PCM (format=%d)" % [label, stream.format])
		_check(stream.loop_mode == AudioStreamWAV.LOOP_DISABLED,
				"%s is a one-shot without looping" % label)
		_check(stream.get_length() >= 0.05 and stream.get_length() <= 0.30,
				"%s is a short impact recording (%.3f s)" % [label, stream.get_length()])
		_check(stream.mix_rate == 48000 and not stream.data.is_empty(),
				"%s retains the source sample rate and nonempty audio" % label)
		hashes[hash(stream.data)] = true
		if stream.format == AudioStreamWAV.FORMAT_16_BITS:
			var peak := 0.0
			for offset in range(0, stream.data.size() - 1, 2):
				peak = maxf(peak, absf(float(stream.data.decode_s16(offset)) / 32768.0))
			_check(peak >= 0.05 and peak < 0.99, "%s has audible signal and clipping headroom" % label)
	_check(hashes.size() == 8, "all eight preloaded transients contain distinct recorded audio")


func _recording_brightness(stream: AudioStreamWAV) -> float:
	# Normalized derivative energy measures recorded brightness independent of gain.
	var energy := 0.0
	var derivative_energy := 0.0
	var previous := 0.0
	for offset in range(0, stream.data.size() - 1, 2):
		var sample := float(stream.data.decode_s16(offset)) / 32768.0
		energy += sample * sample
		derivative_energy += (sample - previous) * (sample - previous)
		previous = sample
	return derivative_energy / maxf(energy, 0.000001)


func _test_material_separation() -> void:
	var darkest_table := INF
	var brightest_paddle := 0.0
	for stream in SoundBank.TABLE_SAMPLES:
		darkest_table = minf(darkest_table, _recording_brightness(stream))
	for stream in SoundBank.PADDLE_SAMPLES:
		brightest_paddle = maxf(brightest_paddle, _recording_brightness(stream))
	_check(darkest_table > brightest_paddle * 2.0,
			"actual recorded paddle body is spectrally distinct from every tabletop variant")
	var pitch_separated := true
	var spectrum_separated := true
	for speed in [0.05, 0.1, 0.5, 1.0, 3.0, 6.0, 9.0, 16.0, 40.0]:
		var table := SoundBank.impact_parameters("table", speed)
		var paddle := SoundBank.impact_parameters("paddle", speed)
		# Worst-case opposite random offsets must not erase the material signature.
		pitch_separated = pitch_separated and float(table["pitch"]) * 0.978 > float(paddle["pitch"]) * 1.022
		spectrum_separated = spectrum_separated and float(table["cutoff_hz"]) * 0.94 \
				> float(paddle["cutoff_hz"]) * 1.06 * 1.4
	_check(pitch_separated, "same-speed tabletop and paddle pitch ranges remain distinct despite jitter")
	_check(spectrum_separated, "same-speed tabletop stays brighter than paddle even at opposite filter jitter")


func _test_parameters() -> void:
	for material in ["table", "paddle", "floor", "net"]:
		var previous := SoundBank.impact_parameters(material, 0.0)
		var monotonic := true
		var bounded := true
		for speed in [0.05, 0.1, 0.5, 2.0, 5.0, 9.0, 16.0, 40.0]:
			var parameters := SoundBank.impact_parameters(material, speed)
			for key in ["volume_db", "pitch", "cutoff_hz"]:
				monotonic = monotonic and float(parameters[key]) >= float(previous[key])
				bounded = bounded and is_finite(float(parameters[key]))
			bounded = bounded and float(parameters["volume_db"]) >= -46.0 \
					and float(parameters["volume_db"]) <= 16.0 \
					and float(parameters["pitch"]) >= 0.7 and float(parameters["pitch"]) <= 1.1 \
					and float(parameters["cutoff_hz"]) >= 1000.0 and float(parameters["cutoff_hz"]) <= 18000.0
			previous = parameters
		_check(monotonic, "%s loudness, pitch and brightness increase monotonically with real speed" % material)
		_check(bounded, "%s parameters remain finite and within playable bounds" % material)
		var reference := 16.0 if material == "paddle" else 9.0
		_check(SoundBank.impact_parameters(material, reference) == SoundBank.impact_parameters(material, 1000000.0),
				"%s extreme speeds cap at its reference impact" % material)
		var invalid_safe := true
		for invalid in [-1.0, NAN, INF, -INF]:
			invalid_safe = invalid_safe and SoundBank.impact_parameters(material, invalid) \
					== SoundBank.impact_parameters(material, 0.0)
		_check(invalid_safe, "%s negative/nonfinite speeds map to safe minimum parameters" % material)
		var soft := SoundBank.impact_parameters(material, 0.1)
		var hard := SoundBank.impact_parameters(material, reference)
		_check(float(hard["volume_db"]) - float(soft["volume_db"]) > 20.0
				and float(hard["cutoff_hz"]) > float(soft["cutoff_hz"]) * 2.0,
				"%s soft/hard contacts differ substantially in loudness and spectral cutoff" % material)
	var table := SoundBank.impact_parameters("table", 5.0)
	var paddle := SoundBank.impact_parameters("paddle", 5.0)
	var floor_parameters := SoundBank.impact_parameters("floor", 5.0)
	var net := SoundBank.impact_parameters("net", 5.0)
	_check(float(net["volume_db"]) < float(table["volume_db"])
			and float(net["cutoff_hz"]) < float(floor_parameters["cutoff_hz"])
			and float(floor_parameters["pitch"]) < float(paddle["pitch"]),
			"net stays subdued and floor timbre stays lower than paddle")


func _test_variation() -> void:
	var bank := SoundBank.new()
	bank._rng.seed = 15791
	for material in ["table", "paddle", "floor", "net"]:
		var previous: AudioStream = null
		var seen: Dictionary = {}
		var no_repeat := true
		var correct_bank := true
		var expected: Array = SoundBank.PADDLE_SAMPLES if material == "paddle" else SoundBank.TABLE_SAMPLES
		for _i in range(256):
			var stream := bank._choose_sample(material)
			no_repeat = no_repeat and stream != previous
			correct_bank = correct_bank and expected.has(stream)
			seen[stream.get_instance_id()] = true
			previous = stream
		_check(no_repeat, "%s never immediately repeats a recording across 256 choices" % material)
		_check(correct_bank and seen.size() == 4, "%s variation uses all four recordings from its bank" % material)
	bank.free()


func _exercise_public_calls(bank: SoundBank, speed: float) -> void:
	bank.play_table(Vector3(-1.0, 1.0, 0.0), speed)
	bank.play_paddle(Vector3(1.0, 1.0, 0.0), speed, false)
	bank.play_net(Vector3.ZERO, speed)
	bank.play_floor(Vector3.ZERO, speed)


func _test_headless_safety() -> void:
	var bus_count := AudioServer.bus_count
	var bank := SoundBank.new()
	add_child(bank)
	_check(bank._players_3d.is_empty() and bank._players_ui.is_empty(),
			"headless ready allocates no dummy playback voices")
	_exercise_public_calls(bank, 6.0)
	bank.play_serve(Vector3.ZERO)
	bank.play_ui_click()
	bank.play_score()
	bank.play_win()
	bank.play_lose()
	bank.stop_all()
	bank.free()
	_check(AudioServer.bus_count == bus_count, "headless public sound calls and cleanup leave buses unchanged")


func _test_mixer() -> void:
	var camera := Camera3D.new()
	camera.position = Vector3(0.0, 1.0, 4.0)
	add_child(camera)
	camera.current = true
	var bus_count := AudioServer.bus_count
	var bank := SoundBank.new()
	add_child(bank)
	bank._rng.seed = 15791
	_check(bank._players_3d.size() == SoundBank.VOICE_COUNT_3D
			and bank._players_ui.size() == SoundBank.VOICE_COUNT_UI,
			"display runtime allocates real 3D and UI voice pools")
	_check(AudioServer.bus_count == bus_count + SoundBank.VOICE_COUNT_3D + 1,
			"each impact voice owns one filter bus and shares one final mix bus")
	var wiring := true
	var unique_filters: Dictionary = {}
	for i in range(bank._players_3d.size()):
		var player: AudioStreamPlayer3D = bank._players_3d[i]
		var bus := AudioServer.get_bus_index(player.bus)
		wiring = wiring and bus > 0 and player.bus == bank._voice_buses[i]
		if bus > 0:
			wiring = wiring and AudioServer.get_bus_send(bus) == bank._impact_bus \
					and AudioServer.get_bus_effect_count(bus) == 1 \
					and AudioServer.is_bus_effect_enabled(bus, 0) \
					and AudioServer.get_bus_effect(bus, 0) == bank._voice_filters[i]
		unique_filters[bank._voice_filters[i].get_instance_id()] = true
	_check(wiring and unique_filters.size() == SoundBank.VOICE_COUNT_3D,
			"3D voices route through independent enabled low-pass filters into the impact mix bus")

	var hard_position := Vector3(-1.0, 1.0, 0.0)
	var soft_position := Vector3(1.0, 1.0, 0.0)
	bank.play_paddle(hard_position, 16.0, false)
	var hard_voice: AudioStreamPlayer3D = bank._players_3d[bank._next_3d - 1]
	var hard_filter: AudioEffectLowPassFilter = bank._voice_filters[bank._next_3d - 1]
	var hard_cutoff := hard_filter.cutoff_hz
	bank.play_paddle(soft_position, 0.1, true)
	var soft_voice: AudioStreamPlayer3D = bank._players_3d[bank._next_3d - 1]
	var soft_filter: AudioEffectLowPassFilter = bank._voice_filters[bank._next_3d - 1]
	_check(hard_voice != soft_voice and hard_voice.playing and soft_voice.playing,
			"hard and soft spatial impacts overlap on separate playing voices")
	_check(hard_voice.global_position.is_equal_approx(hard_position)
			and soft_voice.global_position.is_equal_approx(soft_position),
			"impact voices use actual world collision positions")
	_check(AudioServer.get_bus_volume_db(AudioServer.get_bus_index(hard_voice.bus))
			> AudioServer.get_bus_volume_db(AudioServer.get_bus_index(soft_voice.bus)) + 20.0
			and hard_voice.pitch_scale > soft_voice.pitch_scale,
			"actual playback applies speed-based gain and pitch despite subtle random variation")
	_check(hard_filter.cutoff_hz == hard_cutoff and hard_cutoff > soft_filter.cutoff_hz * 2.0,
			"soft hit lowers its own cutoff without muffling the already-playing hard hit")
	_check(SoundBank.PADDLE_SAMPLES.has(hard_voice.stream)
			and SoundBank.PADDLE_SAMPLES.has(soft_voice.stream) and hard_voice.stream != soft_voice.stream,
			"actual paddle voices play different preloaded recordings")

	bank.play_table(Vector3(-0.5, 0.8, 0.0), 6.0)
	var table_voice: AudioStreamPlayer3D = bank._players_3d[bank._next_3d - 1]
	var table_filter: AudioEffectLowPassFilter = bank._voice_filters[bank._next_3d - 1]
	bank.play_paddle(Vector3(0.5, 0.8, 0.0), 6.0, false)
	var paddle_voice: AudioStreamPlayer3D = bank._players_3d[bank._next_3d - 1]
	var paddle_filter: AudioEffectLowPassFilter = bank._voice_filters[bank._next_3d - 1]
	_check(SoundBank.TABLE_SAMPLES.has(table_voice.stream) and SoundBank.PADDLE_SAMPLES.has(paddle_voice.stream)
			and table_voice.stream != paddle_voice.stream,
			"actual tabletop and paddle events route to distinct recorded material banks")
	_check(table_voice.pitch_scale > paddle_voice.pitch_scale and table_filter.cutoff_hz > paddle_filter.cutoff_hz * 1.4,
			"simultaneous same-speed tabletop and paddle voices retain separate material responses")

	var next_before := bank._next_3d
	for invalid in [-1.0, 0.0, 0.0499, 0.05, NAN, INF, -INF]:
		_exercise_public_calls(bank, invalid)
	_check(bank._next_3d == next_before, "invalid/resting contacts never allocate or steal a playback voice")
	bank.play_ui_click()
	_check(bank._players_ui[0].playing and bank._players_ui[0].stream != null,
			"original menu audio still plays through the UI voice pool")
	# Give the real audio server time to instantiate and advance its playbacks.
	await get_tree().create_timer(0.04).timeout
	_check(hard_voice.has_stream_playback() and soft_voice.has_stream_playback(),
			"Dummy mixer instantiates real spatial stream playbacks")
	var hard_playback: WeakRef = weakref(hard_voice.get_stream_playback())
	var soft_playback: WeakRef = weakref(soft_voice.get_stream_playback())

	# A second bank proves names and cleanup remain isolated across scene instances.
	var second := SoundBank.new()
	add_child(second)
	var isolated := true
	for bus_name in second._voice_buses:
		isolated = isolated and not bank._voice_buses.has(bus_name)
	_check(isolated and AudioServer.bus_count == bus_count + 2 * (SoundBank.VOICE_COUNT_3D + 1),
			"concurrent SoundBank instances allocate distinct voice buses")
	second.free()
	_check(AudioServer.bus_count == bus_count + SoundBank.VOICE_COUNT_3D + 1,
			"freeing one bank preserves the other bank's buses")
	bank.stop_all()
	var stopped := true
	for voice in bank._players_3d + bank._players_ui:
		stopped = stopped and not voice.playing and voice.stream == null
	_check(stopped, "stop_all stops every voice and releases its stream reference")
	var bus_names := bank._voice_buses.duplicate()
	bank.free()
	var removed := true
	for bus_name in bus_names:
		removed = removed and AudioServer.get_bus_index(bus_name) == -1
	_check(removed and AudioServer.bus_count == bus_count,
			"scene exit removes all owned voice buses with no audio bus leak")
	camera.free()
	# AudioServer retires stopped stream playbacks asynchronously on its mix thread.
	await get_tree().create_timer(0.12).timeout
	_check(hard_playback != null and soft_playback != null
			and hard_playback.get_ref() == null and soft_playback.get_ref() == null,
			"audio mix thread retires stopped playback objects after scene exit")


func _capture_impact(bank: SoundBank, capture: AudioEffectCapture, distance: float,
		speed: float, material: String = "paddle", overlapping: bool = false) -> Dictionary:
	capture.clear_buffer()
	# Match the recorded take, jitter and direction so only distance changes.
	bank._rng.seed = 15791
	bank._last_sample.clear()
	var position := Vector3(0.0, 0.0, -distance)
	if material == "table":
		bank.play_table(position, speed)
	else:
		bank.play_paddle(position, speed, true)
	if overlapping:
		bank.play_paddle(position, speed, false)
	await get_tree().create_timer(0.28).timeout
	var frames := capture.get_buffer(capture.get_frames_available())
	var energy := 0.0
	var peak := 0.0
	for frame in frames:
		energy += frame.length_squared()
		peak = maxf(peak, maxf(absf(frame.x), absf(frame.y)))
	return {"energy": energy, "peak": peak, "frames": frames.size(), "samples": frames}


func _test_spatial_mix() -> void:
	var camera := Camera3D.new()
	add_child(camera)
	camera.current = true
	var bus_count := AudioServer.bus_count
	var bank := SoundBank.new()
	add_child(bank)
	var mix_index := AudioServer.get_bus_index(bank._impact_bus)
	_check(mix_index > 0 and AudioServer.get_bus_send(mix_index) == &"Master"
			and AudioServer.get_bus_effect(mix_index, 0) is AudioEffectHardLimiter,
			"all impacts share a final limiter before Master; UI is outside it")
	var capture := AudioEffectCapture.new()
	capture.buffer_length = 0.5
	AudioServer.add_bus_effect(mix_index, capture)
	# Let listener and mixer initialize before measuring real PCM output.
	await get_tree().create_timer(0.12).timeout
	var near: Dictionary = await _capture_impact(bank, capture, 0.75, 4.0)
	var far: Dictionary = await _capture_impact(bank, capture, 4.0, 4.0)
	var distant: Dictionary = await _capture_impact(bank, capture, 6.0, 4.0)
	_check(float(near["energy"]) > 0.0 and float(far["energy"]) > 0.0
			and float(distant["energy"]) > 0.0,
			"real mixer captures non-silent paddle contacts at 0.75, 4 and 6 metres")
	var near_far_db := 10.0 * log(maxf(float(near["energy"]), 0.000000001)
			/ maxf(float(far["energy"]), 0.000000001)) / log(10.0)
	var far_distant_db := 10.0 * log(maxf(float(far["energy"]), 0.000000001)
			/ maxf(float(distant["energy"]), 0.000000001)) / log(10.0)
	_check(near_far_db >= 7.0, "equal-force near/AI-side contacts differ by at least 7 dB (%.2f dB)" % near_far_db)
	_check(far_distant_db >= 2.0, "distance loss continues beyond AI-side distance (%.2f dB)" % far_distant_db)
	_check(float(far["peak"]) >= 0.10 and float(distant["peak"]) >= 0.06,
			"ordinary 4 m/s AI paddle remains audible at 4 and 6 metres (peaks %.3f / %.3f)"
			% [far["peak"], distant["peak"]])
	var table: Dictionary = await _capture_impact(bank, capture, 2.0, 4.0, "table")
	_check(float(table["peak"]) >= 0.10, "normal tabletop bounce stays clear at 2 metres (peak %.3f)" % table["peak"])
	var loud: Dictionary = await _capture_impact(bank, capture, 0.5, 16.0, "paddle", true)
	_check(float(loud["peak"]) > 0.1 and float(loud["peak"]) <= 0.90,
			"overlapping near smashes remain below -1 dBFS ceiling (peak %.4f)" % loud["peak"])
	print("SPATIAL MIX: near/far=%.2f dB far/distant=%.2f dB AI peaks=%.3f/%.3f table=%.3f smash=%.4f"
			% [near_far_db, far_distant_db, far["peak"], distant["peak"], table["peak"], loud["peak"]])
	if OS.get_cmdline_user_args().has("--write-audio-preview"):
		_write_spatial_preview([near, far, distant, table, loud])
	bank.free()
	camera.free()
	await get_tree().create_timer(0.12).timeout
	_check(AudioServer.bus_count == bus_count, "spatial capture run releases every impact and mix bus")


func _write_spatial_preview(clips: Array) -> void:
	var pcm := PackedByteArray()
	for clip in clips:
		for frame in clip["samples"]:
			var offset := pcm.size()
			pcm.resize(offset + 4)
			pcm.encode_s16(offset, int(clampf(frame.x, -1.0, 1.0) * 32767.0))
			pcm.encode_s16(offset + 2, int(clampf(frame.y, -1.0, 1.0) * 32767.0))
		# Keep absolute captured gain; never normalize each distance independently.
		var silence := PackedByteArray()
		silence.resize(int(AudioServer.get_mix_rate() * 0.35) * 4)
		pcm.append_array(silence)
	var wav := AudioStreamWAV.new()
	wav.stereo = true
	wav.mix_rate = int(AudioServer.get_mix_rate())
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.data = pcm
	var error := wav.save_to_wav("res://.tools/audio-source/spatial-distance-preview.wav")
	_check(error == OK, "exports actual spatial mixer preview without gain normalization")
