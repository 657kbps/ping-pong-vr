extends SceneTree

# Optional desktop microbenchmark of the old per-packet allocation pattern
# against the cached codec path. It measures batches, not XR frame latency.
const BATCH_SIZE := 1000
const WARMUP_BATCHES := 20
const SAMPLE_BATCHES := 120
var tx := StreamPeerBuffer.new()
var reader := StreamPeerBuffer.new()
var header_reader := StreamPeerBuffer.new()
var header: Dictionary = {}
var paddle: Dictionary = {}
var pose := Transform3D(Basis.IDENTITY, Vector3(-1.2, 1.1, 0.2))
var linear := Vector3(2, 0, 0)
var angular := Vector3(0, 5, 0)
var checksum := 0.0


func _initialize() -> void:
	call_deferred("_run")


func _batch(reuse: bool) -> int:
	var started := Time.get_ticks_usec()
	for index in range(BATCH_SIZE):
		if reuse:
			OnlineProtocol.reset_packet(tx, OnlineProtocol.PacketType.DATA, 0, 4321, index)
			tx.put_u8(OnlineProtocol.MessageType.PADDLE)
			OnlineProtocol.write_paddle(tx, pose, linear, angular, true)
			tx.resize(tx.get_position())
			var data := tx.data_array
			OnlineProtocol.parse_header(data, header, header_reader)
			reader.data_array = data
			reader.big_endian = true
			reader.seek(OnlineProtocol.HEADER_SIZE + 1)
			OnlineProtocol.read_paddle(reader, paddle)
			checksum += float(header["room"]) + Vector3(paddle["pose"].origin).x
		else:
			# Preserve the pre-fix allocation pattern as an explicit control.
			var packet := OnlineProtocol.make_data(0, 4321, index, OnlineProtocol.MessageType.PADDLE)
			OnlineProtocol.write_paddle(packet, pose, linear, angular, true)
			var data := packet.data_array
			var parsed_header := OnlineProtocol.parse_header(data)
			var input := StreamPeerBuffer.new()
			input.data_array = data
			input.big_endian = true
			input.seek(OnlineProtocol.HEADER_SIZE + 1)
			var parsed_paddle := OnlineProtocol.read_paddle(input)
			checksum += float(parsed_header["room"]) + Vector3(parsed_paddle["pose"].origin).x
	return Time.get_ticks_usec() - started


func _stats(samples: Array[int]) -> Dictionary:
	samples.sort()
	return {"p50_batch_us": samples[int(samples.size() * 0.50)],
		"p95_batch_us": samples[int(samples.size() * 0.95)],
		"p99_batch_us": samples[int(samples.size() * 0.99)]}


func _run() -> void:
	var allocated: Array[int] = []
	var reused: Array[int] = []
	for index in range(WARMUP_BATCHES + SAMPLE_BATCHES):
		var before := 0
		var after := 0
		if index % 2 == 0:
			before = _batch(false)
			after = _batch(true)
		else:
			after = _batch(true)
			before = _batch(false)
		if index >= WARMUP_BATCHES:
			allocated.append(before)
			reused.append(after)
	print("ONLINE_PROTOCOL_BENCHMARK ", JSON.stringify({
		"godot": Engine.get_version_info()["string"], "os": OS.get_name(),
		"cpu": OS.get_processor_name(), "display": DisplayServer.get_name(),
		"resolution": "headless", "msaa": "not rendered", "ffr": "not rendered",
		"refresh": "unpaced CPU loop; no XR runtime", "batch_size": BATCH_SIZE,
		"warmup_batches_per_variant": WARMUP_BATCHES, "sample_batches_per_variant": SAMPLE_BATCHES,
		"before_per_packet_buffers": _stats(allocated), "after_cached_buffers": _stats(reused),
		"checksum": checksum}))
	quit()
