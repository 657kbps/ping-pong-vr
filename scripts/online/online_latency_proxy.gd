class_name OnlineLatencyProxy
extends Node

# Test-only UDP proxy used by the simulated online opponent. It sits between
# OnlineSession and the relay and can delay, jitter, drop, duplicate or black
# out every datagram in both directions, so bots can exercise the same client
# and relay build under bad-network conditions without touching production
# protocol code.
#
# `rtt_ms` is split evenly across the two directions: `--latency-ms=120` adds
# roughly 60 ms one way in each direction, i.e. about 120 ms of peer RTT. Jitter
# is applied per packet and may reorder datagrams, which is realistic for UDP;
# the reliable channel handles duplicates/order while snapshots stay lossy.
# Loss is applied per direction at enqueue time. An outage drops both
# directions and any packet already queued, modeling a Wi-Fi freeze.

var _server := UDPServer.new()
var _relay_host := "127.0.0.1"
var _relay_port := 0
var _delay_up_us := 0
var _delay_down_us := 0
var _jitter_up_us := 0
var _jitter_down_us := 0
var _loss_percent := 0.0
var _duplicate_percent := 0.0
var _outage_start_us := 0
var _outage_end_us := 0
var _links: Array[Dictionary] = []
var _queue: Array[Dictionary] = []
var _rng := RandomNumberGenerator.new()


func start(relay_host: String, relay_port: int, rtt_ms: int, jitter_ms: int = 0,
		loss_percent: float = 0.0, duplicate_percent: float = 0.0) -> int:
	stop()
	_relay_host = relay_host
	_relay_port = relay_port
	var one_way_us := maxi(0, rtt_ms) * 500
	var jitter_us := maxi(0, jitter_ms) * 1000
	_delay_up_us = one_way_us
	_delay_down_us = one_way_us
	# Do not cap jitter by the base delay: zero-latency links can still reorder,
	# which is exactly the condition a localhost test must be able to inject.
	_jitter_up_us = jitter_us
	_jitter_down_us = jitter_us
	_loss_percent = clampf(loss_percent, 0.0, 100.0)
	_duplicate_percent = clampf(duplicate_percent, 0.0, 100.0)
	_outage_start_us = 0
	_outage_end_us = 0
	_rng.randomize()
	if _server.listen(0, "127.0.0.1") != OK:
		return -1
	set_process(true)
	return _server.get_local_port()


func schedule_outage(delay_ms: int, duration_ms: int) -> void:
	var now := Time.get_ticks_usec()
	_outage_start_us = now + maxi(0, delay_ms) * 1000
	_outage_end_us = _outage_start_us + maxi(0, duration_ms) * 1000
	_queue.clear()


func is_outage_active(now: int = -1) -> bool:
	if _outage_end_us <= _outage_start_us:
		return false
	var at := Time.get_ticks_usec() if now < 0 else now
	return at >= _outage_start_us and at < _outage_end_us


func stop() -> void:
	set_process(false)
	_server.stop()
	for link in _links:
		var upstream: PacketPeerUDP = link["up"]
		upstream.close()
	_links.clear()
	_queue.clear()
	_outage_start_us = 0
	_outage_end_us = 0


func get_local_port() -> int:
	return _server.get_local_port() if _server != null else 0


func _process(_delta: float) -> void:
	_server.poll()
	while _server.is_connection_available():
		var downstream := _server.take_connection()
		var upstream := PacketPeerUDP.new()
		if upstream.connect_to_host(_relay_host, _relay_port) != OK:
			upstream.close()
			continue
		_links.append({"down": downstream, "up": upstream})
	var blackout := is_outage_active()
	for link in _links:
		var downstream: PacketPeerUDP = link["down"]
		var upstream: PacketPeerUDP = link["up"]
		while downstream.get_available_packet_count() > 0:
			var data := downstream.get_packet()
			if not blackout:
				_enqueue(upstream, data, _delay_up_us, _jitter_up_us)
		while upstream.get_available_packet_count() > 0:
			var data := upstream.get_packet()
			if not blackout:
				_enqueue(downstream, data, _delay_down_us, _jitter_down_us)
	if blackout:
		# A real outage does not preserve queued datagrams for later delivery.
		_queue.clear()
		return
	_release_due()


func _enqueue(peer: PacketPeerUDP, data: PackedByteArray, base_us: int, jitter_us: int) -> void:
	if _loss_percent > 0.0 and _rng.randf() * 100.0 < _loss_percent:
		return
	var delay_us := maxi(0, base_us + _rng.randi_range(-jitter_us, jitter_us))
	_queue.append({"peer": peer, "data": data, "at": Time.get_ticks_usec() + delay_us})
	if _duplicate_percent > 0.0 and _rng.randf() * 100.0 < _duplicate_percent:
		# Deliver the duplicate in the same batch. The relay/c reliable layer
		# must drop it by sequence/order just like a real duplicated datagram.
		_queue.append({"peer": peer, "data": data, "at": Time.get_ticks_usec() + delay_us})


func _release_due() -> void:
	var now := Time.get_ticks_usec()
	var index := 0
	while index < _queue.size():
		if now >= int(_queue[index]["at"]):
			var peer: PacketPeerUDP = _queue[index]["peer"]
			peer.put_packet(_queue[index]["data"])
			_queue.remove_at(index)
		else:
			index += 1
