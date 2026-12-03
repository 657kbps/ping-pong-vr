class_name OnlineVoice
extends Node

# 16 kHz mono voice. Capture frames are 20 ms (320 samples) and encoded with
# IMA ADPCM (4:1), then sent as:
#   [version u8][current ADPCM frame 163 B][previous ADPCM frame 163 B]
# The previous frame is forward error correction: losing one UDP datagram still
# leaves the missing 20 ms recoverable from the next packet. The receiver also
# applies an adaptive jitter buffer and packet-loss concealment (PLC) so a bad
# network degrades into a short softened syllable instead of repeated stalls.
# No echo cancellation: headphone quality/permissions require device testing.

const MIX_RATE := 16000
const FRAME_SAMPLES := 320
const FRAME_BYTES := FRAME_SAMPLES * 2
const ADPCM_HEADER_BYTES := 3
const ADPCM_BYTES := ADPCM_HEADER_BYTES + (FRAME_SAMPLES >> 1)
const VOICE_VERSION := 1
const VOICE_PAYLOAD_BYTES := 1 + ADPCM_BYTES * 2
const LEGACY_FRAME_BYTES := 640

const BUS_NAME := "VoiceCapture"
const PLAYBACK_BUS_NAME := "VoicePlayback"
const RECORD_PERMISSION := "android.permission.RECORD_AUDIO"

# Keep the generator's own buffer short: the jitter ring, not the audio device,
# owns the latency budget. Prebuffering starts at 60 ms and adapts up to 200 ms
# only when the path is actually jittery or loses packets.
const QUEUE_FRAMES := 16
const QUEUE_BYTES := FRAME_BYTES * QUEUE_FRAMES
const PREBUFFER_MIN_FRAMES := 3
const PREBUFFER_MAX_FRAMES := 10
const PLAYBACK_LOW_WATER_FRAMES := 3
const CONCEAL_LOW_WATER_FRAMES := 2
const MAX_CONCEAL_FRAMES := 5
const MAX_GAP_FILL_FRAMES := 4
const MAX_GAP_RESYNC_FRAMES := 25

# IMA ADPCM quantizer tables. Index 0..88; the step table must stay aligned
# with the decoder or every frame after the first would drift.
const ADPCM_INDEX_TABLE := [-1, -1, -1, -1, 2, 4, 6, 8,
	-1, -1, -1, -1, 2, 4, 6, 8]
const ADPCM_STEP_TABLE := [7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21,
	23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107,
	118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408,
	449, 494, 544, 598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411,
	1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428,
	4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635,
	13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767]

var enabled := true
var muted := false
var packets_sent := 0
var packets_received := 0

var _session: OnlineSession
var _capture: AudioEffectCapture
var _mic_player: AudioStreamPlayer
var _generator_player: AudioStreamPlayer
var _playback: AudioStreamGeneratorPlayback
var _playback_capacity := 0

# Capture/encode buffers. Reused for every frame: no per-packet allocations.
var _pcm_frame := PackedByteArray()
var _pcm_count := 0
var _adpcm_current := PackedByteArray()
var _adpcm_previous := PackedByteArray()
var _voice_packet := PackedByteArray()
var _encode_predictor := 0
var _encode_index := 0

# Receive/playback ring. Frames are decoded PCM16 before entering the queue.
var _rx := PackedByteArray()
var _rx_read := 0
var _rx_count := 0
var _rx_seq := -1
var _decode_pcm := PackedByteArray()
var _last_decoded := PackedByteArray()
var _conceal_scratch := PackedByteArray()
var _gap_conceal_frames := 0
var _play_conceal_frames := 0
var _output := PackedVector2Array()
var _resample_pos := 0.0
var _play_started := false
var _prebuffer_frames := PREBUFFER_MIN_FRAMES
var _steady_play_sec := 0.0
var _bus_index := -1
var _playback_bus_index := -1
var _initialized := false
var _permission_granted := false

# Detailed voice diagnostics are emitted at event boundaries and in a 2 s
# summary. Never per audio frame: the voice path runs at 50 packets/s.
var debug_logger: Node = null
var _diag_enabled := OnlineSecurity.diag_enabled()
var _stats_accum := 0.0
var _captured_frames := 0
var _tx_bytes := 0
var _rx_bytes := 0
var _play_underruns := 0
var _prebuffer_count := 0
var _rx_drop_count := 0
var _sample_count := 0
var _sample_sq_sum := 0.0
var _sample_peak := 0
var _rx_overflows := 0


func _diag(tag: String, detail: String) -> void:
	if not _diag_enabled:
		return
	print("VOICE_DIAG ", tag, " | ", detail)
	if debug_logger != null and debug_logger.has_method("log_external"):
		debug_logger.log_external("VOICE_" + tag, detail)


func _state_text() -> String:
	return "enabled=%s muted=%s connected=%s initialized=%s permission=%s packets_sent=%d packets_received=%d queue_bytes=%d prebuffer_frames=%d seq=%d capture=%s playback=%s capacity=%d" % [
		enabled, muted, _session != null and _session.connected, _initialized,
		_permission_granted, packets_sent, packets_received, _rx_count,
		_prebuffer_frames, _rx_seq, _capture != null, _playback != null, _playback_capacity]


func setup(session_ref: OnlineSession) -> void:
	_session = session_ref
	_session.voice_received.connect(_on_voice_received)
	# A room can replace its guest while the host's OnlineVoice instance stays
	# alive. The new peer starts its voice sequence at 1, so the receive ring and
	# sequence must not keep the previous player's state.
	_session.peer_joined.connect(_on_peer_audio_changed)
	_session.peer_reconnected.connect(_on_peer_audio_changed)
	_pcm_frame.resize(FRAME_BYTES)
	_adpcm_current.resize(ADPCM_BYTES)
	_adpcm_previous.resize(ADPCM_BYTES)
	_voice_packet.resize(VOICE_PAYLOAD_BYTES)
	_rx.resize(QUEUE_BYTES)
	_decode_pcm.resize(FRAME_BYTES)
	_last_decoded.resize(FRAME_BYTES)
	_conceal_scratch.resize(FRAME_BYTES)
	_output.resize(FRAME_SAMPLES)
	_clear_codec_state()
	_diag("SETUP", "sample_rate=%d frame_bytes=%d adpcm_bytes=%d payload=%d prebuffer=%d queue=%d %s" % [
		MIX_RATE, FRAME_BYTES, ADPCM_BYTES, VOICE_PAYLOAD_BYTES,
		PREBUFFER_MIN_FRAMES * FRAME_BYTES, QUEUE_BYTES, _state_text()])
	if enabled:
		_initialize_audio()


func _initialize_audio() -> void:
	if _initialized or DisplayServer.get_name() == "headless":
		return
	_initialized = true
	_diag("INIT", "display=%s android=%s %s" % [DisplayServer.get_name(), OS.has_feature("android"), _state_text()])
	_setup_capture_bus()
	_setup_playback()
	if OS.has_feature("android"):
		_permission_granted = OS.get_granted_permissions().has(RECORD_PERMISSION)
		if not _permission_granted:
			_diag("PERMISSION_REQUEST", "permission=%s granted_before=false %s" % [
				RECORD_PERMISSION, _state_text()])
			get_tree().on_request_permissions_result.connect(_on_permission_result)
			OS.request_permission(RECORD_PERMISSION)
			return
	else:
		_permission_granted = true
	_setup_microphone()


func _on_permission_result(permission: String, granted: bool) -> void:
	if permission != RECORD_PERMISSION:
		return
	_diag("PERMISSION_RESULT", "permission=%s granted=%s %s" % [permission, granted, _state_text()])
	_permission_granted = granted
	if granted and enabled:
		_setup_microphone()


func set_enabled(value: bool) -> void:
	_diag("SET_ENABLED", "value=%s %s" % [value, _state_text()])
	enabled = value
	if value and _session != null:
		_initialize_audio()
		if _permission_granted:
			_setup_microphone()
	if _mic_player != null:
		_mic_player.stream_paused = not value or muted
	if _generator_player != null:
		_generator_player.stream_paused = not value
	_clear_queues()


func set_muted(value: bool) -> void:
	_diag("SET_MUTED", "value=%s %s" % [value, _state_text()])
	muted = value
	if _mic_player != null:
		_mic_player.stream_paused = value or not enabled
	_pcm_count = 0
	_resample_pos = 0.0
	_reset_encoder()
	if _capture != null:
		_capture.clear_buffer()


func _reset_encoder() -> void:
	_encode_predictor = 0
	_encode_index = 0
	_adpcm_previous.fill(0)


func _clear_codec_state() -> void:
	_pcm_count = 0
	_resample_pos = 0.0
	_encode_predictor = 0
	_encode_index = 0
	if _adpcm_previous.size() > 0:
		_adpcm_previous.fill(0)
	if _last_decoded.size() > 0:
		_last_decoded.fill(0)


func _clear_queues() -> void:
	if _diag_enabled:
		_diag("CLEAR_QUEUES", "before_pcm=%d before_queue=%d %s" % [
			_pcm_count, _rx_count, _state_text()])
	_pcm_count = 0
	_rx_read = 0
	_rx_count = 0
	_rx_seq = -1
	_resample_pos = 0.0
	_play_started = false
	_prebuffer_frames = PREBUFFER_MIN_FRAMES
	_steady_play_sec = 0.0
	_gap_conceal_frames = 0
	_play_conceal_frames = 0
	_reset_encoder()
	if _last_decoded.size() > 0:
		_last_decoded.fill(0)
	if _capture != null:
		_capture.clear_buffer()
	if _playback != null:
		_playback.clear_buffer()


func _setup_capture_bus() -> void:
	_bus_index = AudioServer.get_bus_index(BUS_NAME)
	if _bus_index < 0:
		_bus_index = AudioServer.bus_count
		AudioServer.add_bus(_bus_index)
		AudioServer.set_bus_name(_bus_index, BUS_NAME)
		AudioServer.set_bus_send(_bus_index, "Master")
		AudioServer.set_bus_volume_db(_bus_index, -80.0)
	# Remove rumble before the capture tap; the raw stream otherwise spends
	# ADPCM bits on frequencies speech does not need.
	var has_high_pass := false
	for index in range(AudioServer.get_bus_effect_count(_bus_index)):
		if AudioServer.get_bus_effect(_bus_index, index) is AudioEffectHighPassFilter:
			has_high_pass = true
			break
	if not has_high_pass:
		var high_pass := AudioEffectHighPassFilter.new()
		high_pass.cutoff_hz = 90.0
		high_pass.resonance = 0.5
		AudioServer.add_bus_effect(_bus_index, high_pass, 0)
	_capture = null
	for index in range(AudioServer.get_bus_effect_count(_bus_index)):
		var effect := AudioServer.get_bus_effect(_bus_index, index)
		if effect is AudioEffectCapture:
			_capture = effect
			break
	if _capture == null:
		_capture = AudioEffectCapture.new()
		_capture.buffer_length = 0.2
		AudioServer.add_bus_effect(_bus_index, _capture)
	_diag("CAPTURE_BUS", "bus=%d name=%s effects=%d capture_buffer_s=%.3f %s" % [
		_bus_index, BUS_NAME, AudioServer.get_bus_effect_count(_bus_index),
		_capture.buffer_length, _state_text()])


func _setup_playback_bus() -> void:
	_playback_bus_index = AudioServer.get_bus_index(PLAYBACK_BUS_NAME)
	if _playback_bus_index < 0:
		_playback_bus_index = AudioServer.bus_count
		AudioServer.add_bus(_playback_bus_index)
		AudioServer.set_bus_name(_playback_bus_index, PLAYBACK_BUS_NAME)
		AudioServer.set_bus_send(_playback_bus_index, "Master")
		AudioServer.set_bus_volume_db(_playback_bus_index, 0.0)
	# Soft compression keeps quiet speech audible and stops loud syllables from
	# clipping after ADPCM; high-pass removes headset handling rumble.
	if AudioServer.get_bus_effect_count(_playback_bus_index) == 0:
		var high_pass := AudioEffectHighPassFilter.new()
		high_pass.cutoff_hz = 90.0
		high_pass.resonance = 0.5
		AudioServer.add_bus_effect(_playback_bus_index, high_pass)
		var compressor := AudioEffectCompressor.new()
		compressor.threshold = -18.0
		compressor.ratio = 2.5
		compressor.attack_us = 5_000.0
		compressor.release_ms = 80.0
		AudioServer.add_bus_effect(_playback_bus_index, compressor)
	_diag("PLAYBACK_BUS", "bus=%d name=%s effects=%d %s" % [
		_playback_bus_index, PLAYBACK_BUS_NAME,
		AudioServer.get_bus_effect_count(_playback_bus_index), _state_text()])


func _setup_microphone() -> void:
	if _capture == null or _mic_player != null or not enabled:
		return
	_mic_player = AudioStreamPlayer.new()
	_mic_player.name = "VoiceMicrophone"
	_mic_player.stream = AudioStreamMicrophone.new()
	_mic_player.bus = BUS_NAME
	add_child(_mic_player)
	_mic_player.play()
	_mic_player.stream_paused = muted
	_diag("MIC_START", "stream=microphone bus=%s muted=%s %s" % [BUS_NAME, muted, _state_text()])


func _setup_playback() -> void:
	if _generator_player != null:
		return
	_setup_playback_bus()
	var stream := AudioStreamGenerator.new()
	stream.mix_rate = MIX_RATE
	stream.buffer_length = 0.08
	_generator_player = AudioStreamPlayer.new()
	_generator_player.name = "VoicePlayback"
	_generator_player.stream = stream
	_generator_player.bus = PLAYBACK_BUS_NAME
	add_child(_generator_player)
	_generator_player.play()
	_playback = _generator_player.get_stream_playback() as AudioStreamGeneratorPlayback
	# The generator rounds its ring capacity to a power of two.
	_playback_capacity = _playback.get_frames_available() if _playback != null else 0
	_diag("PLAYBACK_INIT", "mix_rate=%d buffer_frames=%d capacity=%d %s" % [
		MIX_RATE, int(float(MIX_RATE) * 0.08), _playback_capacity, _state_text()])


func _process(delta: float) -> void:
	if not enabled:
		return
	_capture_available()
	_play_available(delta)
	if _diag_enabled:
		_stats_accum += delta
		if _stats_accum >= 2.0:
			_stats_accum = 0.0
			var rms := sqrt(_sample_sq_sum / float(maxi(_sample_count, 1))) / 32768.0
			_diag("STATS", "captured_frames=%d rms=%.3f peak=%.3f tx_bytes=%d rx_bytes=%d play_underruns=%d prebuffers=%d rx_overflows=%d %s" % [
				_captured_frames, rms, float(_sample_peak) / 32768.0, _tx_bytes, _rx_bytes,
				_play_underruns, _prebuffer_count, _rx_overflows, _state_text()])
			_captured_frames = 0
			_tx_bytes = 0
			_rx_bytes = 0
			_sample_count = 0
			_sample_sq_sum = 0.0
			_sample_peak = 0


func _capture_available() -> void:
	if _capture == null:
		return
	if muted or _session == null or not _session.connected:
		_capture.clear_buffer()
		_pcm_count = 0
		_resample_pos = 0.0
		return
	var frames := _capture.get_frames_available()
	if frames <= 0:
		return
	_captured_frames += frames
	var captured := _capture.get_buffer(frames)
	var step := maxf(1.0, AudioServer.get_mix_rate()) / float(MIX_RATE)
	var position := _resample_pos
	while position < float(captured.size()):
		var first := int(position)
		var second := mini(first + 1, captured.size() - 1)
		var fraction := position - float(first)
		var left := lerpf(float(captured[first].x), float(captured[second].x), fraction)
		var right := lerpf(float(captured[first].y), float(captured[second].y), fraction)
		var sample := int(clampf((left + right) * 0.5, -1.0, 1.0) * 32767.0)
		_sample_count += 1
		_sample_sq_sum += float(sample * sample)
		_sample_peak = maxi(_sample_peak, absi(sample))
		_pcm_frame[_pcm_count] = sample & 0xFF
		_pcm_frame[_pcm_count + 1] = (sample >> 8) & 0xFF
		_pcm_count += 2
		if _pcm_count == FRAME_BYTES:
			_encode_pcm_frame()
			_send_voice_frame()
			_pcm_count = 0
		position += step
	_resample_pos = position - float(captured.size())


func _encode_pcm_frame() -> void:
	var predictor := _encode_predictor
	var index := _encode_index
	_adpcm_current[0] = (predictor >> 8) & 0xFF
	_adpcm_current[1] = predictor & 0xFF
	_adpcm_current[2] = index
	var input := 0
	var output := ADPCM_HEADER_BYTES
	while input < FRAME_BYTES:
		var packed := 0
		for half in range(2):
			var low := int(_pcm_frame[input]) | (int(_pcm_frame[input + 1]) << 8)
			var sample := low - 65536 if low >= 32768 else low
			var step := int(ADPCM_STEP_TABLE[index])
			var nibble := 0
			var delta := step >> 3
			var diff := sample - predictor
			if diff >= 0:
				if diff >= step:
					nibble = 4
					diff -= step
					delta += step
				if diff >= (step >> 1):
					nibble |= 2
					diff -= step >> 1
					delta += step >> 1
				if diff >= (step >> 2):
					nibble |= 1
					delta += step >> 2
			else:
				nibble = 8
				diff = -diff
				if diff >= step:
					nibble |= 4
					diff -= step
					delta += step
				if diff >= (step >> 1):
					nibble |= 2
					diff -= step >> 1
					delta += step >> 1
				if diff >= (step >> 2):
					nibble |= 1
					delta += step >> 2
				delta = -delta
			predictor = clampi(predictor + delta, -32768, 32767)
			index = clampi(index + int(ADPCM_INDEX_TABLE[nibble]), 0, 88)
			packed |= nibble << (half * 4)
			input += 2
		_adpcm_current[output] = packed
		output += 1
	_encode_predictor = predictor
	_encode_index = index


func _send_voice_frame() -> void:
	if _session == null or not _session.connected:
		return
	_voice_packet[0] = VOICE_VERSION
	for index in range(ADPCM_BYTES):
		_voice_packet[1 + index] = _adpcm_current[index]
		_voice_packet[1 + ADPCM_BYTES + index] = _adpcm_previous[index]
	_session.send_voice(_voice_packet)
	packets_sent += 1
	_tx_bytes += VOICE_PAYLOAD_BYTES
	if packets_sent == 1 or packets_sent % 100 == 0:
		_diag("TX_PACKET", "packets_sent=%d bytes=%d %s" % [packets_sent, _tx_bytes, _state_text()])
	var swap := _adpcm_previous
	_adpcm_previous = _adpcm_current
	_adpcm_current = swap


func _decode_adpcm_frame(source: PackedByteArray, offset: int,
		target: PackedByteArray) -> bool:
	if source.size() < offset + ADPCM_BYTES:
		return false
	var predictor := (int(source[offset]) << 8) | int(source[offset + 1])
	if predictor >= 32768:
		predictor -= 65536
	var index := clampi(int(source[offset + 2]), 0, 88)
	var output := 0
	var cursor := offset + ADPCM_HEADER_BYTES
	for sample_index in range(FRAME_SAMPLES):
		var packed := int(source[cursor + (sample_index >> 1)])
		var nibble := (packed >> 4) & 0xF if (sample_index & 1) != 0 else packed & 0xF
		var step := int(ADPCM_STEP_TABLE[index])
		var delta := step >> 3
		if nibble & 4:
			delta += step
		if nibble & 2:
			delta += step >> 1
		if nibble & 1:
			delta += step >> 2
		if nibble & 8:
			predictor -= delta
		else:
			predictor += delta
		predictor = clampi(predictor, -32768, 32767)
		index = clampi(index + int(ADPCM_INDEX_TABLE[nibble]), 0, 88)
		target[output] = predictor & 0xFF
		target[output + 1] = (predictor >> 8) & 0xFF
		output += 2
	return true


func _on_peer_audio_changed() -> void:
	_rx_seq = -1
	_clear_queues()
	_diag("PEER_AUDIO_RESET", "%s" % _state_text())


func _on_voice_received(payload: PackedByteArray, seq: int) -> void:
	if not enabled:
		_rx_drop_count += 1
		if _diag_enabled and (_rx_drop_count == 1 or _rx_drop_count % 100 == 0):
			_diag("RX_DROP", "count=%d size=%d enabled=%s %s" % [
				_rx_drop_count, payload.size(), enabled, _state_text()])
		return
	var framed := payload.size() == VOICE_PAYLOAD_BYTES and int(payload[0]) == VOICE_VERSION
	var legacy := payload.size() == LEGACY_FRAME_BYTES
	if not framed and not legacy:
		_rx_drop_count += 1
		if _diag_enabled and (_rx_drop_count == 1 or _rx_drop_count % 100 == 0):
			_diag("RX_DROP", "count=%d size=%d framed=%s legacy=%s %s" % [
				_rx_drop_count, payload.size(), framed, legacy, _state_text()])
		return
	packets_received += 1
	_rx_bytes += payload.size()
	if packets_received == 1 or packets_received % 100 == 0:
		_diag("RX_PACKET", "packets_received=%d bytes=%d queue=%d seq=%d framed=%s %s" % [
			packets_received, _rx_bytes, _rx_count, seq, framed, _state_text()])
	if _rx_seq >= 0:
		if not OnlineReliableChannel.newer(seq, _rx_seq):
			return
		var expected := OnlineReliableChannel.advance(_rx_seq)
		var gap := (seq - expected) & 0xFFFFFFFF
		if gap > MAX_GAP_RESYNC_FRAMES:
			_resync_after_outage(gap)
			gap = 0
		elif gap > 0:
			_fill_voice_gap(gap, framed, payload)
	_rx_seq = seq
	if framed:
		if _decode_adpcm_frame(payload, 1, _decode_pcm):
			_enqueue_pcm(_decode_pcm)
	else:
		# Rolling-update compatibility: a peer still sending raw PCM16.
		_enqueue_pcm(payload)
	_gap_conceal_frames = 0


func _fill_voice_gap(gap: int, framed: bool, payload: PackedByteArray) -> void:
	# The framed payload carries the previous frame as FEC, so the last missing
	# packet can be recovered exactly. Earlier misses use fading PLC.
	var recover_previous := framed
	var conceal_frames := gap - (1 if recover_previous else 0)
	conceal_frames = clampi(conceal_frames, 0, MAX_GAP_FILL_FRAMES)
	for _index in range(conceal_frames):
		_enqueue_concealment()
	if recover_previous:
		if _decode_adpcm_frame(payload, 1 + ADPCM_BYTES, _decode_pcm):
			_enqueue_pcm(_decode_pcm)
		else:
			_enqueue_concealment()
	if _diag_enabled:
		_diag("RX_GAP", "missing=%d concealed=%d fec=%s queue=%d %s" % [
			gap, conceal_frames, recover_previous, _rx_count, _state_text()])


func _resync_after_outage(gap: int) -> void:
	# A long mute, reconnect or outage must not accumulate hundreds of ms of
	# fading. Drop the stale queue and rebuild the jitter buffer from the next
	# real packet.
	_rx_read = 0
	_rx_count = 0
	_play_started = false
	_steady_play_sec = 0.0
	_gap_conceal_frames = 0
	_play_conceal_frames = 0
	_last_decoded.fill(0)
	if _playback != null:
		_playback.clear_buffer()
	_diag("RX_RESYNC", "missing=%d %s" % [gap, _state_text()])


func _write_ring_frame(frame: PackedByteArray, update_last: bool) -> void:
	if _rx_count + FRAME_BYTES > QUEUE_BYTES:
		_rx_overflows += 1
		if _diag_enabled and (_rx_overflows == 1 or _rx_overflows % 100 == 0):
			_diag("RX_OVERFLOW", "count=%d queue=%d capacity=%d %s" % [
				_rx_overflows, _rx_count, QUEUE_BYTES, _state_text()])
		_rx_read = (_rx_read + FRAME_BYTES) % QUEUE_BYTES
		_rx_count -= FRAME_BYTES
	var write_index := (_rx_read + _rx_count) % QUEUE_BYTES
	var first := mini(FRAME_BYTES, QUEUE_BYTES - write_index)
	for index in range(first):
		_rx[write_index + index] = frame[index]
		if update_last:
			_last_decoded[index] = frame[index]
	for index in range(first, FRAME_BYTES):
		var target := index - first
		_rx[target] = frame[index]
		if update_last:
			_last_decoded[index] = frame[index]
	_rx_count += FRAME_BYTES


func _enqueue_pcm(frame: PackedByteArray) -> void:
	_write_ring_frame(frame, true)


func _enqueue_concealment() -> void:
	var factor := maxf(0.0, 1.0 - 0.25 * float(_gap_conceal_frames + 1))
	for index in range(FRAME_SAMPLES):
		var low := int(_last_decoded[index * 2]) | (int(_last_decoded[index * 2 + 1]) << 8)
		if low >= 32768:
			low -= 65536
		var sample := int(clampf(float(low) * factor, -32768.0, 32767.0))
		_conceal_scratch[index * 2] = sample & 0xFF
		_conceal_scratch[index * 2 + 1] = (sample >> 8) & 0xFF
	_write_ring_frame(_conceal_scratch, false)
	_gap_conceal_frames += 1


func _play_available(delta: float) -> void:
	if _playback == null:
		return
	var buffered := _playback_capacity - _playback.get_frames_available()
	if not _play_started:
		_refresh_prebuffer_target()
		if _rx_count < _prebuffer_frames * FRAME_BYTES:
			return
		_play_started = true
		_play_conceal_frames = 0
		_steady_play_sec = 0.0
		_prebuffer_count += 1
		if _diag_enabled:
			_diag("PLAYBACK_START", "prebuffer_frames=%d queue=%d %s" % [
				_prebuffer_frames, _rx_count, _state_text()])
	# Keep the device ring shallow; the jitter ring owns the latency.
	while _rx_count >= FRAME_BYTES \
			and buffered < PLAYBACK_LOW_WATER_FRAMES * FRAME_SAMPLES \
			and _playback.can_push_buffer(FRAME_SAMPLES):
		_push_queue_frame()
		buffered += FRAME_SAMPLES
		_play_conceal_frames = 0
	# Generator is about to drain: synthesize a short faded tail so a late
	# packet does not become a hard gap. The jitter target is raised once per
	# outage so future bursts have more headroom.
	if _rx_count < FRAME_BYTES and buffered < CONCEAL_LOW_WATER_FRAMES * FRAME_SAMPLES \
			and _playback.can_push_buffer(FRAME_SAMPLES):
		if _play_conceal_frames < MAX_CONCEAL_FRAMES:
			if _play_conceal_frames == 0:
				_play_underruns += 1
				_prebuffer_frames = clampi(_prebuffer_frames + 1,
						PREBUFFER_MIN_FRAMES, PREBUFFER_MAX_FRAMES)
				if _diag_enabled:
					_diag("PLAYBACK_UNDERRUN", "underruns=%d target=%d queue=%d %s" % [
						_play_underruns, _prebuffer_frames, _rx_count, _state_text()])
			_push_playback_concealment()
			buffered += FRAME_SAMPLES
		elif buffered == 0:
			_play_started = false
			_play_conceal_frames = 0
			_prebuffer_frames = clampi(_prebuffer_frames + 1,
					PREBUFFER_MIN_FRAMES, PREBUFFER_MAX_FRAMES)
			if _diag_enabled:
				_diag("PLAYBACK_DRAINED", "target=%d %s" % [_prebuffer_frames, _state_text()])
	if _play_started:
		_steady_play_sec += delta
		if _steady_play_sec >= 10.0:
			_steady_play_sec = 0.0
			if _play_conceal_frames == 0 and _prebuffer_frames > PREBUFFER_MIN_FRAMES:
				_prebuffer_frames -= 1


func _refresh_prebuffer_target() -> void:
	var jitter_frames := PREBUFFER_MIN_FRAMES
	if _session != null:
		jitter_frames += int(ceil(clampf(_session.jitter_ms, 0.0, 200.0) / 25.0))
	_prebuffer_frames = clampi(maxi(_prebuffer_frames, jitter_frames),
			PREBUFFER_MIN_FRAMES, PREBUFFER_MAX_FRAMES)


func _push_queue_frame() -> void:
	for index in range(FRAME_SAMPLES):
		var low := int(_rx[(_rx_read + index * 2) % QUEUE_BYTES])
		var high := int(_rx[(_rx_read + index * 2 + 1) % QUEUE_BYTES])
		var sample := low | (high << 8)
		if sample >= 32768:
			sample -= 65536
		var value := float(sample) / 32768.0
		_output[index] = Vector2(value, value)
	_playback.push_buffer(_output)
	_rx_read = (_rx_read + FRAME_BYTES) % QUEUE_BYTES
	_rx_count -= FRAME_BYTES


func _push_playback_concealment() -> void:
	var factor := maxf(0.0, 1.0 - 0.25 * float(_play_conceal_frames + 1))
	for index in range(FRAME_SAMPLES):
		var low := int(_last_decoded[index * 2]) | (int(_last_decoded[index * 2 + 1]) << 8)
		if low >= 32768:
			low -= 65536
		var sample := int(clampf(float(low) * factor, -32768.0, 32767.0))
		var value := float(sample) / 32768.0
		_output[index] = Vector2(value, value)
	_playback.push_buffer(_output)
	_play_conceal_frames += 1


func get_queue_bytes() -> int:
	return _rx_count


func get_prebuffer_frames() -> int:
	return _prebuffer_frames


func get_play_underruns() -> int:
	return _play_underruns


func get_rx_overflows() -> int:
	return _rx_overflows


# Test-only synthetic input: encode one PCM16 mono frame (640 B) through the
# same ADPCM/FEC path as the microphone capture. Never called by the game.
func send_test_pcm(frame: PackedByteArray) -> bool:
	if frame.size() != FRAME_BYTES or _session == null or not _session.connected:
		return false
	for index in range(FRAME_BYTES):
		_pcm_frame[index] = frame[index]
	_encode_pcm_frame()
	_send_voice_frame()
	return true


# Test-only inspection of the last decoded real/FEC frame; the playback ring
# is not drained because headless bots have no AudioStreamGenerator.
func get_last_decoded_frame() -> PackedByteArray:
	return _last_decoded.duplicate()
