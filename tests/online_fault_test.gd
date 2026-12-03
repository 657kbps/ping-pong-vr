extends SceneTree

# Faults injected at the datagram boundary of the real Node.js relay. Two
# per-client UDP proxies drop, delay, reorder and duplicate packets, and every
# assertion observes what the wire actually produced. Server-internal rules
# (let/serve faults/grace expiry) live in relay/test/, not here.
# Deliberately runs on wall time, not --fixed-fps.

class DatagramProxy extends Node:
	var server := UDPServer.new()
	var relay_port := 0
	var blocked := false
	# Fault tables keyed by message id: MessageType for DATA packets, negative
	# PacketType for control packets (e.g. -ROOM). Each entry fires once.
	var drop_down_once: Dictionary = {}
	var drop_up_once: Dictionary = {}
	var hold_up: Dictionary = {}
	var duplicate_up: Dictionary = {}
	var delay_down_us: Dictionary = {}
	var links: Array = []
	var held: Array = []
	var delayed: Array = []

	func start(target_port: int) -> int:
		relay_port = target_port
		if server.listen(0, "127.0.0.1") != OK:
			return -1
		return server.get_local_port()

	func _process(_delta: float) -> void:
		server.poll()
		while server.is_connection_available():
			var downstream := server.take_connection()
			var upstream := PacketPeerUDP.new()
			upstream.connect_to_host("127.0.0.1", relay_port)
			links.append({"down": downstream, "up": upstream})
		for index in range(links.size()):
			var downstream: PacketPeerUDP = links[index]["down"]
			var upstream: PacketPeerUDP = links[index]["up"]
			while downstream.get_available_packet_count() > 0:
				_relay_upstream(index, downstream.get_packet(), upstream)
			while upstream.get_available_packet_count() > 0:
				_relay_downstream(downstream, upstream.get_packet())
		_release_delayed()

	func _relay_upstream(index: int, data: PackedByteArray, upstream: PacketPeerUDP) -> void:
		if blocked:
			return
		var message := _message_of(data)
		if bool(drop_up_once.get(message, false)):
			drop_up_once[message] = false
			return
		if bool(hold_up.get(message, false)):
			# Withhold this packet until the next one arrives, which reorders them.
			hold_up[message] = false
			held.append({"link": upstream, "data": data})
			return
		upstream.put_packet(data)
		if bool(duplicate_up.get(message, false)):
			duplicate_up[message] = false
			upstream.put_packet(data)
		_flush_held(index, upstream)

	func _relay_downstream(downstream: PacketPeerUDP, data: PackedByteArray) -> void:
		if blocked:
			return
		var message := _message_of(data)
		if bool(drop_down_once.get(message, false)):
			drop_down_once[message] = false
			return
		# Delay stays active until the test clears it, so the RTT estimator keeps
		# seeing the same path instead of averaging the delay away.
		var delay := int(delay_down_us.get(message, 0))
		if delay > 0:
			delayed.append({"down": downstream, "data": data,
				"at": Time.get_ticks_usec() + delay})
			return
		downstream.put_packet(data)

	func _flush_held(index: int, upstream: PacketPeerUDP) -> void:
		for cursor in range(held.size() - 1, -1, -1):
			if held[cursor]["link"] == upstream:
				upstream.put_packet(held[cursor]["data"])
				held.remove_at(cursor)
		# Keep the link index meaningful for callers that inspect it.
		if index < 0:
			return

	func _release_delayed() -> void:
		var now := Time.get_ticks_usec()
		for cursor in range(delayed.size() - 1, -1, -1):
			if now >= int(delayed[cursor]["at"]):
				var downstream: PacketPeerUDP = delayed[cursor]["down"]
				downstream.put_packet(delayed[cursor]["data"])
				delayed.remove_at(cursor)

	# DATA packets carry a message id; control packets are addressed as -type so
	# both fit in one integer key without colliding with MessageType values.
	func _message_of(data: PackedByteArray) -> int:
		var header := OnlineProtocol.parse_header(data)
		if header.is_empty():
			return -1
		if int(header["type"]) != OnlineProtocol.PacketType.DATA:
			return -int(header["type"])
		var reliable := (int(header["flags"]) & OnlineProtocol.FLAG_RELIABLE) != 0
		var offset := OnlineProtocol.payload_offset(reliable)
		return int(data[offset]) if data.size() > offset else -1

	func stop() -> void:
		set_process(false)
		server.stop()
		for link in links:
			link["up"].close()
		links.clear()
		held.clear()
		delayed.clear()


var checks := 0
var failures := 0
var relay: TestRelay
var host_proxy: DatagramProxy
var guest_proxy: DatagramProxy
var host: OnlineSession
var guest: OnlineSession
var hits := 0
var host_hits := 0
# Latest authoritative snapshot as the host's client mirror sees it.
var state: Dictionary = {"scores": [0, 0], "phase": 0, "rally_id": 0, "reason": 0}


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, label: String) -> void:
	checks += 1
	if ok:
		print("PASS: ", label)
	else:
		failures += 1
		printerr("FAIL: ", label)


func wait_until(predicate: Callable, milliseconds: int = 2000) -> bool:
	var deadline := Time.get_ticks_usec() + milliseconds * 1000
	while Time.get_ticks_usec() < deadline:
		if bool(predicate.call()):
			return true
		await process_frame
	return bool(predicate.call())


func elapsed(milliseconds: int) -> void:
	var until := Time.get_ticks_usec() + milliseconds * 1000
	while Time.get_ticks_usec() < until:
		await process_frame


func _run() -> void:
	_test_channel_boundaries()
	relay = TestRelay.new()
	if not relay.start():
		print("ONLINE FAULT TEST RESULT: 0 checks, 1 failures")
		quit(1)
		return
	check(true, "spawns the Node.js relay")
	await _connect_clients()
	if host == null or not host.connected or not guest.connected:
		_finish()
		return
	check(await wait_until(func(): return int(state["phase"]) == OnlineProtocol.Phase.WAITING_SERVE,
			8000), "real sessions start server match")
	await _test_authentication()
	await _test_reliable_scoring()
	await _test_snapshot_order()
	await _test_idle_and_recovery()
	await _test_expiration()
	_finish()


func _connect_clients() -> void:
	host_proxy = DatagramProxy.new()
	guest_proxy = DatagramProxy.new()
	host = OnlineSession.new()
	guest = OnlineSession.new()
	for node in [host_proxy, guest_proxy, host, guest]:
		root.add_child(node)
	# Withholding the first ROOM forces the client to fall back on its idempotent
	# CREATE retry instead of failing the join.
	host_proxy.drop_down_once[-OnlineProtocol.PacketType.ROOM] = true
	var host_proxy_port := host_proxy.start(relay.port)
	var guest_proxy_port := guest_proxy.start(relay.port)
	check(host_proxy_port > 0 and guest_proxy_port > 0, "UDP fault proxies bind")
	host.match_received.connect(func(data: Dictionary): state = data.duplicate(true))
	host.hit_received.connect(func(_data): host_hits += 1)

	host.create_room("127.0.0.1", host_proxy_port)
	check(await wait_until(func(): return host.connected, 5000),
			"lost first ROOM is recovered by application handshake retry")
	check(host.room_code >= 1000 and host.room_code <= 9999 and host.local_slot == 0,
			"duplicate CREATE reuses the relay-allocated room and slot")
	guest.join_room("127.0.0.1", guest_proxy_port, host.room_code)
	check(await wait_until(func(): return guest.connected and host.peer_connected, 5000),
			"guest joins through the UDP proxy")
	host.send_ready()
	guest.send_ready()


func _finish() -> void:
	if host != null:
		host.close()
	if guest != null:
		guest.close()
	if host_proxy != null:
		host_proxy.stop()
	if guest_proxy != null:
		guest_proxy.stop()
	if relay != null:
		relay.stop()
	for node in [host, guest, host_proxy, guest_proxy]:
		if node != null:
			node.queue_free()
	await process_frame
	print("ONLINE FAULT TEST RESULT: %d checks, %d failures" % [checks, failures])
	quit(1 if failures else 0)


func _test_channel_boundaries() -> void:
	var channel := OnlineReliableChannel.new()
	var delivered: Array[int] = []
	channel.delivered.connect(func(data): delivered.append(int(data[0])))
	channel.receive(PackedByteArray([2]), 200, 2)
	check(delivered.is_empty(), "first out-of-order reliable packet waits for sequence one")
	channel.receive(PackedByteArray([1]), 100, 1)
	channel.receive(PackedByteArray([1]), 100, 1)
	check(delivered == [1, 2], "out-of-order and duplicated reliable events are delivered once in order")
	channel.receive_order = 0xFFFFFFFF
	channel.receive(PackedByteArray([3]), 300, 0xFFFFFFFF)
	channel.receive(PackedByteArray([4]), 400, 1)
	check(delivered == [1, 2, 3, 4], "ordered reliable stream crosses u32 wrap without a gap")
	channel.track(500, PackedByteArray([5]), 100)
	channel.poll(100 + OnlineReliableChannel.TIMEOUT_US)
	check(channel.failed and channel.pending.has(500),
			"exhausted reliability forces reconnect instead of silently losing an event")


func _wait_serve() -> bool:
	return await wait_until(func(): return int(state["phase"]) == OnlineProtocol.Phase.WAITING_SERVE, 8000)


func _serve(stroke: int) -> void:
	host.send_hit(stroke, 0, Vector3(-1.1, 1.1, 0), Vector3(4, -1, 0), Vector3.ZERO,
			Vector3(-1.1, 1.1, 0), Vector3.RIGHT)


func _test_authentication() -> void:
	var matches := [0]
	guest.match_received.connect(func(_data): matches[0] += 1)
	for spoof_slot in [0, OnlineProtocol.SERVER_SLOT]:
		var packet := OnlineProtocol.make_data(spoof_slot, host.room_code, 1_000_001,
				OnlineProtocol.MessageType.MATCH)
		OnlineProtocol.write_match(packet, OnlineProtocol.Phase.GAME_OVER, 0, [999, 0], [3, 0], 1, 0, 0)
		host._send_bytes(packet.data_array)
	await elapsed(120)
	check(state["scores"] == [0, 0] and guest._last_match_seq < 1_000_001,
			"forged MATCH and server slot never reach the forwarding path")
	var before := int(matches[0])
	check(await wait_until(func(): return matches[0] > before, 2000),
			"official snapshots remain usable after forged snapshots")
	# A reliable HIT with the message id but no payload must not dispatch.
	var malformed := OnlineProtocol.make_reliable(0, host.room_code, 900)
	malformed.put_u32(1)
	malformed.put_u8(OnlineProtocol.MessageType.HIT)
	host._send_bytes(malformed.data_array)
	await elapsed(120)
	check(int(state["phase"]) == OnlineProtocol.Phase.WAITING_SERVE,
			"truncated HIT cannot alter match phase")
	# A client may not publish a room it does not own.
	var foreign := OnlineProtocol.make_data(0, host.room_code + 1, 900, OnlineProtocol.MessageType.MATCH)
	OnlineProtocol.write_match(foreign, OnlineProtocol.Phase.GAME_OVER, 0, [7, 0], [3, 0], 1, 0, 0)
	guest._send_bytes(foreign.data_array)
	await elapsed(120)
	check(state["scores"] == [0, 0], "room-mismatched packet is dropped before the reducer")


func _test_reliable_scoring() -> void:
	guest.hit_received.connect(func(_data): hits += 1)
	# Lose one ACK in each direction and one downstream HIT delivery attempt.
	host_proxy.drop_up_once[OnlineProtocol.MessageType.ACK] = true
	host_proxy.drop_down_once[OnlineProtocol.MessageType.ACK] = true
	host_proxy.drop_down_once[OnlineProtocol.MessageType.HIT] = true
	_serve(101)
	check(await wait_until(func(): return hits == 1, 5000),
			"server independently retransmits a lost downstream HIT")
	await elapsed(400)
	check(hits == 1, "lost upstream and downstream HIT ACKs retry without redelivering the hit")

	# Hold the first bounce and duplicate the second: the relay must still reduce
	# them into one legal serve.
	guest_proxy.hold_up[OnlineProtocol.MessageType.EVENT] = true
	guest_proxy.duplicate_up[OnlineProtocol.MessageType.EVENT] = true
	guest.send_event(OnlineProtocol.BallEvent.TABLE_BOUNCE, 1, Vector3(0.7, 0.76, 0), 2)
	guest.send_event(OnlineProtocol.BallEvent.TABLE_BOUNCE, -1, Vector3(-0.7, 0.76, 0), 2)
	await elapsed(400)
	check(state["scores"] == [0, 0] and int(state["phase"]) == OnlineProtocol.Phase.RALLY,
			"reordered and duplicated serve bounces do not become a fault")
	guest.send_event(OnlineProtocol.BallEvent.FLOOR, -1, Vector3(-1.2, 0, 0), 2)
	check(await wait_until(func(): return state["scores"] == [1, 0], 4000),
			"terminal event awards exactly one point")
	check(await _wait_serve(), "relay advances to the next serve after the point pause")

	var stale := guest.rally_id
	guest.rally_id = stale - 1
	guest.send_event(OnlineProtocol.BallEvent.TABLE_BOUNCE, 1, Vector3.ZERO, 2)
	guest.rally_id = stale
	await elapsed(200)
	check(int(state["phase"]) == OnlineProtocol.Phase.WAITING_SERVE and state["scores"] == [1, 0],
			"late previous-rally event cannot change the new serve")

	_serve(102)
	check(await wait_until(func(): return hits == 2, 5000),
			"next rally HIT survives a preceding stale reliable event")
	# The return HIT must wait for the two bounces that causally precede it.
	# Hold the own-half bounce so the receiver-half bounce and the return HIT
	# overtake it; the ordered stream must restore the causal order.
	guest_proxy.hold_up[OnlineProtocol.MessageType.EVENT] = true
	guest.send_event(OnlineProtocol.BallEvent.TABLE_BOUNCE, 1, Vector3(0.7, 0.76, 0), 2)
	guest.send_event(OnlineProtocol.BallEvent.TABLE_BOUNCE, -1, Vector3(-0.7, 0.76, 0), 2)
	guest.send_hit(201, 0, Vector3(-1.1, 1, 0), Vector3(4, 1, 0), Vector3.ZERO,
			Vector3.ZERO, Vector3.RIGHT)
	check(await wait_until(func(): return host_hits >= 1, 4000),
			"causally ordered return HIT reaches the opponent")
	check(int(state["phase"]) == OnlineProtocol.Phase.RALLY and state["scores"] == [1, 0],
			"reordered bounce and return do not cause a false volley point")


func _test_snapshot_order() -> void:
	var latest := [Vector3.ZERO]
	guest.paddle_received.connect(func(data): latest[0] = data["pose"].origin)
	var first := host._begin_message(OnlineProtocol.MessageType.PADDLE, false)
	OnlineProtocol.write_paddle(first, Transform3D(Basis.IDENTITY, Vector3(1, 1, 0)),
			Vector3.ZERO, Vector3.ZERO, true)
	first.resize(first.get_position())
	var old_data := first.data_array
	host.send_paddle(Transform3D(Basis.IDENTITY, Vector3(2, 1, 0)), Vector3.ZERO, Vector3.ZERO)
	host._send_bytes(old_data)
	await elapsed(200)
	check(latest[0].x == 2.0, "late paddle snapshot is discarded before the relay restamps it")

	var audio := [0]
	guest.voice_received.connect(func(_data, _seq): audio[0] += 1)
	var pcm := PackedByteArray()
	pcm.resize(OnlineVoice.VOICE_PAYLOAD_BYTES)
	pcm[0] = OnlineVoice.VOICE_VERSION
	host.send_voice(pcm)
	var duplicate := host._tx.data_array
	host._send_bytes(duplicate)
	await elapsed(200)
	check(audio[0] == 1, "duplicate voice packet is not played twice")

	var voice := OnlineVoice.new()
	voice.enabled = false
	root.add_child(voice)
	voice.setup(guest)
	voice._on_voice_received(pcm, 1)
	check(not voice._initialized and voice._mic_player == null and voice.get_queue_bytes() == 0,
			"disabled voice initializes no audio capture and buffers no received speech")
	voice.enabled = true
	for index in range(20):
		voice._on_voice_received(pcm, index + 1)
	check(voice.get_queue_bytes() == OnlineVoice.QUEUE_BYTES, "voice jitter ring stays bounded under burst traffic")
	voice.set_enabled(false)
	check(voice.get_queue_bytes() == 0, "disabling voice clears queued speech")
	voice.set_enabled(true)
	voice._setup_playback() # Dummy mixer still exposes the real generator ring.
	var fed_frames := OnlineVoice.PREBUFFER_MAX_FRAMES
	for index in range(fed_frames):
		voice._on_voice_received(pcm, 1000 + index)
	voice._play_available(0)
	check(voice._play_started
			and voice.get_queue_bytes() == (fed_frames - OnlineVoice.PLAYBACK_LOW_WATER_FRAMES) * OnlineVoice.FRAME_BYTES,
			"generator capacity rounding does not restart prebuffering after the initial batch")
	voice._on_voice_received(pcm, 1000 + fed_frames)
	voice._play_available(0)
	check(voice.get_queue_bytes() == (fed_frames - OnlineVoice.PLAYBACK_LOW_WATER_FRAMES + 1) * OnlineVoice.FRAME_BYTES
			and voice._play_started,
			"the next twenty-millisecond packet plays without waiting for another three-packet batch")
	voice.free()


func _test_idle_and_recovery() -> void:
	host_proxy.delay_down_us[OnlineProtocol.MessageType.PEER_PONG] = 120_000
	check(await wait_until(func(): return host.rtt_ms >= host.relay_rtt_ms + 80.0, 6000),
			"RTT measures full peer echo path rather than the client-relay heartbeat")
	host_proxy.delay_down_us[OnlineProtocol.MessageType.PEER_PONG] = 0

	# No OnlineMatch exists here, so nothing but the 1 Hz heartbeat keeps the
	# slots alive. Four seconds is beyond the three-heartbeat server timeout.
	await elapsed(4000)
	check(host.connected and guest.connected and host.peer_connected,
			"heartbeat-only clients remain in the room beyond the peer timeout")

	var saw_pause := [false]
	host.match_received.connect(func(snapshot):
		if int(snapshot["phase"]) == OnlineProtocol.Phase.PAUSED:
			saw_pause[0] = true)
	guest_proxy.blocked = true
	check(await wait_until(func(): return guest.is_reconnecting and not guest.connected, 9000),
			"silent UDP blackhole triggers receive timeout and automatic reconnect")
	check(await wait_until(func(): return guest.reconnect_attempt >= 2, 10_000),
			"failed reconnect attempt retries within the original grace deadline")
	check(saw_pause[0] and int(state["phase"]) == OnlineProtocol.Phase.PAUSED,
			"server pauses the match while the UDP path is blackholed")
	guest_proxy.blocked = false
	check(await wait_until(func(): return guest.connected, 10_000),
			"restoring UDP automatically rejoins the reserved token slot")
	check(guest.local_slot == 1 and state["scores"] == [1, 0],
			"reconnect preserves slot and completed points")
	host.send_ready()
	guest.send_ready()
	check(await _wait_serve(), "both READY messages resume with a fresh serve after recovery")


func _test_expiration() -> void:
	var lost := [0]
	guest.connection_lost.connect(func(): lost[0] += 1)
	guest.simulate_transport_loss()
	guest._reconnect_deadline_us = Time.get_ticks_usec() - 1
	guest._process(0)
	check(guest._closed and not guest.is_reconnecting and lost[0] == 1,
			"absolute reconnect deadline terminates retries exactly once")

	# A token the relay never issued must be refused instead of taking the slot.
	var expired := OnlineSession.new()
	root.add_child(expired)
	var rejected := [false]
	expired.relay_error.connect(func(reason):
		rejected[0] = reason == OnlineProtocol.ERROR_RECONNECT_EXPIRED)
	expired.reconnect_room("127.0.0.1", relay.port, host.room_code,
			"expired-token-0000000000000000")
	check(await wait_until(func(): return rejected[0], 5000),
			"unknown reconnect token cannot take a room slot back")
	expired.close()
	expired.queue_free()
