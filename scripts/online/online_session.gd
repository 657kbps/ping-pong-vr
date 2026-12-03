class_name OnlineSession
extends Node

signal room_joined(slot: int, room_code: int, peer_present: bool)
signal reconnected(slot: int, room_code: int, peer_present: bool)
signal reconnecting(attempt: int)
signal peer_joined
signal peer_left
signal peer_disconnected(grace_ms: int)
signal peer_reconnected
signal relay_error(reason: int)
signal rtt_updated(rtt_ms: float, jitter_ms: float)
signal paddle_received(data: Dictionary)
signal hit_received(data: Dictionary)
signal hit_acknowledged(stroke_id: int)
signal ball_received(data: Dictionary)
signal event_received(data: Dictionary)
signal match_received(data: Dictionary)
signal ready_received(slot: int)
signal voice_received(payload: PackedByteArray, seq: int)
signal connection_lost
signal room_list_received(rooms: Array)

const HANDSHAKE_RETRY_US := 500_000
const PING_INTERVAL_US := 1_000_000
const MAX_PACKETS_PER_FRAME := 128
const CONNECT_TIMEOUT_US := 8_000_000
const RECEIVE_TIMEOUT_US := 4_000_000
const RECONNECT_RETRY_US := 500_000
const RECONNECT_WINDOW_US := 45_000_000
const RECONNECT_WINDOW_MS := 45_000
# An explicit leave during a reconnect only needs enough time to regain the
# transport and send LEAVE; do not keep the background helper alive for the
# full match-reconnect grace window.
const LEAVE_RECONNECT_WINDOW_US := 10_000_000
# The lobby socket is not a game session: it must notice a dead relay so the
# menu can recreate it instead of polling a black hole forever.
const LOBBY_RECEIVE_TIMEOUT_US := 4_000_000

var local_slot := -1
var room_code := 0
var rally_id := 0
var connected := false
var peer_connected := false
var is_host := false
var is_reconnecting := false
var reconnect_attempt := 0
# RTT of the complete client -> relay -> peer -> relay -> client path.
var rtt_ms := 0.0
var relay_rtt_ms := 0.0
var jitter_ms := 0.0
var packets_sent := 0
var packets_received := 0
var voice_packets_sent := 0
var voice_packets_received := 0
var voice_packets_dropped := 0
var voice_packets_missing := 0
var voice_bytes_sent := 0
var voice_bytes_received := 0
var ball_packets_sent := 0
var ball_packets_received := 0

# Detailed online diagnostics go to the same per-session DebugLogger file as
# match/paddle/voice events. Keep it event-level: never log every simulation tick.
var debug_logger: Node = null
var _diag_enabled := OnlineSecurity.diag_enabled()

var _host := ""
var _port := 0
var _requested_room := 0
var _create := false
var _password := ""
var _lobby := false
var _token := ""
var _closed := true
var _leave_after_reconnect := false
var _udp: PacketPeerUDP
var _connect_started_us := 0
var _handshake_next_us := 0
var _reconnect_next_us := 0
var _reconnect_deadline_us := 0
var _ping_next_us := 0
# A single "last ping" stamp loses responses whose RTT exceeds the 1 Hz ping
# interval (documented bot latency goes up to 5 s). Keep a short queue instead.
var _relay_ping_stamps: Array[int] = []
var _peer_ping_stamps: Array[int] = []
const PING_STAMP_HISTORY := 8
var _last_receive_us := 0
var _seq := 0
var _pending_seq := 0
var _voice_seq := 0
var _last_voice_seq := -1
var _last_paddle_seq := -1
var _last_match_seq := -1
var _last_peer_event_seq := -1
var _channel := OnlineReliableChannel.new()
var _tx := StreamPeerBuffer.new()
var _ack_tx := StreamPeerBuffer.new()
var _reader := StreamPeerBuffer.new()
var _header_reader := StreamPeerBuffer.new()
var _header: Dictionary = {}
var _paddle_data: Dictionary = {}
var _ball_data: Dictionary = {}
var _match_data: Dictionary = {"scores": [0, 0], "games": [0, 0]}
var _peer_ever_present := false


func _diag(tag: String, detail: String) -> void:
	if not _diag_enabled:
		return
	print("ONLINE_SESSION_DIAG ", tag, " | ", detail)
	if debug_logger != null and debug_logger.has_method("log_external"):
		debug_logger.log_external("SESSION_" + tag, detail)


func _state_text() -> String:
	return "closed=%s connected=%s peer=%s lobby=%s slot=%d room=%d rally=%d host=%s:%d create=%s reconnect=%s attempts=%d rtt=%.1f relay_rtt=%.1f jitter=%.1f tx=%d rx=%d voice_tx=%d voice_rx=%d voice_drop=%d voice_missing=%d" % [
		_closed, connected, peer_connected, _lobby, local_slot, room_code, rally_id,
		_host, _port, _create, is_reconnecting, reconnect_attempt, rtt_ms,
		relay_rtt_ms, jitter_ms, packets_sent, packets_received,
		voice_packets_sent, voice_packets_received, voice_packets_dropped, voice_packets_missing]


func _ready() -> void:
	_channel.delivered.connect(_deliver_reliable)
	_channel.ack_required.connect(_send_ack)
	_channel.retransmit.connect(_send_bytes)
	set_process(false)


func create_room(host: String, port: int, password: String = "") -> bool:
	# Creation has no room argument at all; the relay is the only allocator.
	# PPV3 CREATE packets contain no room field.
	return _connect(host, port, 0, true, password, "")


func join_room(host: String, port: int, target_room: int, password: String = "") -> bool:
	return _connect(host, port, target_room, false, password, "")


func reconnect_room(host: String, port: int, target_room: int, reconnect_token: String) -> bool:
	return _connect(host, port, target_room, false, "", reconnect_token)


func _connect(host: String, port: int, requested_room: int, create: bool,
		password: String, reconnect_token: String) -> bool:
	var wire_room := 0 if create else requested_room
	_diag("CONNECT", "host=%s port=%d requested_room=%s create=%s password_len=%d token_len=%d reconnect=%s" % [
		host, port, "auto" if create else "%d" % requested_room, create, password.length(),
		reconnect_token.length(), not reconnect_token.is_empty()])
	close()
	_host = host
	_port = port
	_requested_room = wire_room
	_create = create
	_password = password.left(OnlineProtocol.MAX_PASSWORD_LENGTH)
	_token = reconnect_token
	_lobby = false
	_closed = false
	is_reconnecting = not reconnect_token.is_empty()
	reconnect_attempt = 0
	_reconnect_deadline_us = Time.get_ticks_usec() + RECONNECT_WINDOW_US if is_reconnecting else 0
	connected = false
	peer_connected = false
	local_slot = -1
	room_code = requested_room if is_reconnecting else 0
	rally_id = 0
	is_host = create
	_seq = 0
	_peer_ever_present = false
	rtt_ms = 0.0
	relay_rtt_ms = 0.0
	jitter_ms = 0.0
	if not _open_transport():
		_diag("CONNECT_FAILED", "udp_open_failed %s" % _state_text())
		return false
	_diag("CONNECT_OPENED", _state_text())
	set_process(true)
	return true


# Lobby-only transport: no CREATE/JOIN handshake, only LIST requests. The menu
# uses this to browse joinable rooms without allocating a room or a player slot.
func connect_lobby(host: String, port: int) -> bool:
	_diag("LOBBY_CONNECT", "host=%s port=%d" % [host, port])
	close()
	_host = host
	_port = port
	_requested_room = 0
	_create = false
	_password = ""
	_token = ""
	_lobby = true
	_closed = false
	is_reconnecting = false
	connected = false
	peer_connected = false
	local_slot = -1
	room_code = 0
	if not _open_transport():
		return false
	set_process(true)
	return true


func is_lobby_active() -> bool:
	return _lobby and not _closed and _udp != null


func request_room_list() -> bool:
	if not is_lobby_active():
		return false
	OnlineProtocol.reset_packet(_tx, OnlineProtocol.PacketType.LIST, 0, 0, _next_seq())
	_flush(_tx)
	return true


func _open_transport() -> bool:
	_diag("TRANSPORT_OPEN", "host=%s port=%d reconnect=%s attempt=%d" % [_host, _port, is_reconnecting, reconnect_attempt])
	_close_transport()
	_channel.reset()
	_last_voice_seq = -1
	_last_paddle_seq = -1
	_last_match_seq = -1
	_last_peer_event_seq = -1
	_relay_ping_stamps.clear()
	_peer_ping_stamps.clear()
	_udp = PacketPeerUDP.new()
	if _udp.connect_to_host(_host, _port) != OK:
		_close_transport()
		return false
	_handshake_next_us = 0
	_connect_started_us = Time.get_ticks_usec()
	_last_receive_us = _connect_started_us
	return true


func _close_transport() -> void:
	if _udp != null:
		_udp.close()
	_udp = null


func request_leave() -> void:
	# Explicitly leaving while the UDP path is down: keep the session alive in
	# the background just long enough to reconnect and send LEAVE, so the relay
	# frees the seat/forfeits immediately instead of making the opponent wait
	# for the 45 s match grace window. The node frees itself when done.
	if _closed:
		return
	if connected:
		close()
		return
	if is_reconnecting and not _token.is_empty():
		_leave_after_reconnect = true
		_reconnect_deadline_us = mini(_reconnect_deadline_us,
				Time.get_ticks_usec() + LEAVE_RECONNECT_WINDOW_US)
		_diag("LEAVE_PENDING", _state_text())
		return
	close()


func close() -> void:
	if _closed:
		return
	_diag("CLOSE", _state_text())
	_leave_after_reconnect = false
	if connected:
		OnlineProtocol.reset_packet(_tx, OnlineProtocol.PacketType.LEAVE, local_slot, room_code, _next_seq())
		_flush(_tx)
	_relay_ping_stamps.clear()
	_peer_ping_stamps.clear()
	_closed = true
	_close_transport()
	_channel.reset()
	connected = false
	peer_connected = false
	is_reconnecting = false
	_lobby = false
	local_slot = -1
	set_process(false)


func simulate_transport_loss() -> void:
	_handle_transport_lost(Time.get_ticks_usec())


func _process(_delta: float) -> void:
	if _closed:
		return
	var now := Time.get_ticks_usec()
	if is_reconnecting and now >= _reconnect_deadline_us:
		_fail_connection(OnlineProtocol.ERROR_RECONNECT_EXPIRED)
		return
	if _udp == null:
		if is_reconnecting and now >= _reconnect_next_us:
			_try_reconnect(now)
		return
	# PacketPeerUDP polls the bound socket lazily; there is no explicit poll().
	# Application control packets use idempotent requests; a lost ROOM must not
	# strand the connection.
	if not _lobby and not connected and now >= _handshake_next_us:
		_handshake_next_us = now + HANDSHAKE_RETRY_US
		_send_app_handshake()
	var processed := 0
	while _udp != null and _udp.get_available_packet_count() > 0 and processed < MAX_PACKETS_PER_FRAME:
		var data := _udp.get_packet()
		packets_received += 1
		_handle_packet(data)
		processed += 1
	if _closed or _udp == null:
		return
	# A lobby socket only answers room-list polls; the menu owns poll cadence.
	if _lobby:
		if now - _last_receive_us > LOBBY_RECEIVE_TIMEOUT_US:
			_diag("LOBBY_TIMEOUT", "age_ms=%.0f %s" % [
				float(now - _last_receive_us) / 1000.0, _state_text()])
			close()
		return
	if connected:
		if now - _last_receive_us > RECEIVE_TIMEOUT_US:
			_handle_transport_lost(now)
			return
		if now >= _ping_next_us:
			_ping_next_us = now + PING_INTERVAL_US
			_send_ping(now)
		_channel.poll(now)
		if _channel.failed:
			_handle_transport_lost(now)
	elif now - _connect_started_us > CONNECT_TIMEOUT_US:
		_handle_transport_lost(now)


func _send_app_handshake() -> void:
	var kind := OnlineProtocol.PacketType.RECONNECT if is_reconnecting else (
		OnlineProtocol.PacketType.CREATE if _create else OnlineProtocol.PacketType.JOIN)
	if kind == OnlineProtocol.PacketType.CREATE:
		OnlineProtocol.reset_create_packet(_tx, 0, _next_seq())
	else:
		# RECONNECT carries the room code learned from the ROOM reply, even when
		# this session was originally created as host.
		OnlineProtocol.reset_packet(_tx, kind, 0, _requested_room, _next_seq())
	if is_reconnecting:
		OnlineProtocol.write_string8(_tx, _token)
	else:
		OnlineProtocol.write_string8(_tx, _password)
	_flush(_tx)


func _handle_transport_lost(now: int) -> void:
	if _closed:
		return
	_diag("TRANSPORT_LOST", "age_ms=%.0f token=%s %s" % [
		float(now - _last_receive_us) / 1000.0, not _token.is_empty(), _state_text()])
	_close_transport()
	connected = false
	peer_connected = false
	_channel.reset()
	if _token.is_empty():
		# Never reached a room: this is a first-connection failure, not an
		# expired reconnect token.
		_fail_connection(OnlineProtocol.ERROR_CONNECT_TIMEOUT)
		return
	var first_attempt := not is_reconnecting
	if first_attempt:
		is_reconnecting = true
		reconnect_attempt = 0
		_reconnect_deadline_us = now + RECONNECT_WINDOW_US
		reconnecting.emit(0)
	_reconnect_next_us = now if first_attempt else now + RECONNECT_RETRY_US


func _try_reconnect(now: int) -> void:
	reconnect_attempt += 1
	_diag("RECONNECT_ATTEMPT", "attempt=%d remaining_ms=%.0f %s" % [
		reconnect_attempt, float(_reconnect_deadline_us - now) / 1000.0, _state_text()])
	_reconnect_next_us = now + RECONNECT_RETRY_US
	reconnecting.emit(reconnect_attempt)
	_open_transport() # A failed attempt retries until the absolute deadline.


func _fail_connection(reason: int) -> void:
	_diag("FAIL", "reason=%d leave_pending=%s %s" % [reason, _leave_after_reconnect,
		_state_text()])
	var finish_background_leave := _leave_after_reconnect
	close()
	relay_error.emit(reason)
	connection_lost.emit()
	if finish_background_leave:
		queue_free()


func _next_seq() -> int:
	_seq = OnlineReliableChannel.advance(_seq)
	return _seq


func _send_bytes(data: PackedByteArray) -> void:
	if _udp == null:
		return
	if data.size() <= OnlineProtocol.MAX_PACKET_SIZE and _udp.put_packet(data) == OK:
		packets_sent += 1


func _flush(packet: StreamPeerBuffer) -> void:
	packet.resize(packet.get_position())
	_send_bytes(packet.data_array)


func _send_ping(now: int) -> void:
	_remember_stamp(_relay_ping_stamps, now)
	OnlineProtocol.reset_packet(_tx, OnlineProtocol.PacketType.PING, local_slot, room_code, _next_seq())
	_tx.put_u64(now)
	_flush(_tx)
	if peer_connected:
		_remember_stamp(_peer_ping_stamps, now)
		var packet := _begin_message(OnlineProtocol.MessageType.PEER_PING, false)
		packet.put_u64(now)
		_finish_message(packet, false)


func _remember_stamp(stamps: Array[int], now: int) -> void:
	stamps.append(now)
	while stamps.size() > PING_STAMP_HISTORY:
		stamps.remove_at(0)


func _take_stamp(stamps: Array[int], echoed: int) -> bool:
	var index := stamps.find(echoed)
	if index < 0:
		return false
	stamps.remove_at(index)
	return true


func _handle_packet(data: PackedByteArray) -> void:
	OnlineProtocol.parse_header(data, _header, _header_reader)
	if _header.is_empty():
		return
	var kind := int(_header["type"])
	if connected and int(_header["room"]) != room_code:
		return
	_reader.big_endian = true
	_reader.data_array = data
	_reader.seek(OnlineProtocol.HEADER_SIZE)
	match kind:
		OnlineProtocol.PacketType.ROOM:
			_handle_room(_reader, _header)
		OnlineProtocol.PacketType.PONG:
			if not connected or int(_header["slot"]) != OnlineProtocol.SERVER_SLOT or _reader.get_available_bytes() != 8:
				return
			var echoed := _reader.get_u64()
			if echoed > 0 and _take_stamp(_relay_ping_stamps, echoed):
				var sample := float(Time.get_ticks_usec() - echoed) / 1000.0
				relay_rtt_ms = sample if relay_rtt_ms <= 0.0 else lerpf(relay_rtt_ms, sample, 0.25)
		OnlineProtocol.PacketType.PEER_JOINED:
			if not connected:
				return
			if _accept_peer_event(int(_header["seq"])):
				if peer_connected:
					# Fast reconnect: the relay paused the match, but this client
					# never observed PEER_LEFT, so the presence bit did not change.
					# Still surface the event so the lobby sends READY again.
					peer_reconnected.emit()
				else:
					_set_peer_present(true)
		OnlineProtocol.PacketType.PEER_LEFT:
			if not connected or _reader.get_available_bytes() < 5:
				return
			_reader.get_u8()
			var grace_ms := _reader.get_u32()
			if _accept_peer_event(int(_header["seq"])):
				_set_peer_present(false, grace_ms)
		OnlineProtocol.PacketType.ERROR:
			if _reader.get_available_bytes() != 1:
				return
			_fail_connection(_reader.get_u8())
			return
		OnlineProtocol.PacketType.ROOM_LIST:
			if _lobby and int(_header["slot"]) == OnlineProtocol.SERVER_SLOT:
				room_list_received.emit(OnlineProtocol.read_room_list(_reader))
		OnlineProtocol.PacketType.DATA:
			if not connected:
				return
			_handle_data(data, _header)
		_:
			return
	_last_receive_us = Time.get_ticks_usec()


func _handle_room(packet: StreamPeerBuffer, header: Dictionary) -> void:
	var token := OnlineProtocol.read_string8(packet)
	if token.length() != 32 or packet.get_available_bytes() != 9 or int(header["slot"]) > 1:
		return
	var present := packet.get_u8() != 0
	if connected:
		return # Duplicate ROOM does not reset streams or emit READY again.
	local_slot = int(header["slot"])
	room_code = int(header["room"])
	_requested_room = room_code
	_token = token
	var was_reconnecting := is_reconnecting
	is_reconnecting = false
	connected = true
	peer_connected = present
	_peer_ever_present = present
	_ping_next_us = 0
	_last_receive_us = Time.get_ticks_usec()
	# ROOM carries the peer presence at join time and is newer than any MATCH
	# snapshot queued before the join. Seed the peer-event sequence so such a
	# stale snapshot cannot flip presence after PEER_JOINED.
	_last_peer_event_seq = int(header["seq"])
	_diag("ROOM_JOINED", "slot=%d room=%d peer_present=%s reconnected=%s leave_pending=%s %s" % [
		local_slot, room_code, present, was_reconnecting, _leave_after_reconnect, _state_text()])
	if _leave_after_reconnect:
		# The user already left while the transport was down. Send LEAVE now,
		# then release this background helper without starting a match.
		close()
		queue_free()
		return
	if was_reconnecting:
		reconnected.emit(local_slot, room_code, present)
	else:
		room_joined.emit(local_slot, room_code, present)


func _accept_peer_event(seq: int) -> bool:
	if _last_peer_event_seq >= 0 and not OnlineReliableChannel.newer(seq, _last_peer_event_seq):
		return false
	_last_peer_event_seq = seq
	return true


func _set_peer_present(value: bool, grace_ms: int = -1) -> void:
	if peer_connected == value:
		return
	var was_present := peer_connected
	_diag("PEER_PRESENT", "old=%s new=%s grace_ms=%d %s" % [
		was_present, value, grace_ms, _state_text()])
	peer_connected = value
	if value:
		_last_paddle_seq = -1
		_last_voice_seq = -1
		# A first join and a reconnect are different events; emitting both made
		# callers send READY twice and overwrite the reconnect HUD message.
		if _peer_ever_present:
			peer_reconnected.emit()
		else:
			peer_joined.emit()
		_peer_ever_present = true
	else:
		rtt_ms = 0.0
		_peer_ping_stamps.clear()
		if was_present:
			# Periodic MATCH masks carry no grace value; use the server's full
			# reconnect window when PEER_LEFT was lost in transit.
			var effective_grace := grace_ms if grace_ms >= 0 else RECONNECT_WINDOW_MS
			peer_disconnected.emit(effective_grace)
			peer_left.emit()


func _handle_data(data: PackedByteArray, header: Dictionary) -> void:
	var reliable := (int(header["flags"]) & OnlineProtocol.FLAG_RELIABLE) != 0
	var offset := OnlineProtocol.payload_offset(reliable)
	if data.size() <= offset:
		return
	var message := int(data[offset])
	var sender := int(header["slot"])
	if not OnlineProtocol.valid_message(message, reliable, data.size() - offset - 1):
		return
	if message == OnlineProtocol.MessageType.MATCH or message == OnlineProtocol.MessageType.ACK:
		if sender != OnlineProtocol.SERVER_SLOT:
			return
	elif sender != 1 - local_slot:
		return
	if reliable:
		_reader.data_array = data
		_reader.big_endian = true
		_reader.seek(OnlineProtocol.HEADER_SIZE)
		var order := _reader.get_u32()
		_channel.receive(data, int(header["seq"]), order)
	else:
		_dispatch_data(data, header, false)


func _deliver_reliable(data: PackedByteArray) -> void:
	OnlineProtocol.parse_header(data, _header, _header_reader)
	_dispatch_data(data, _header, true)


func _dispatch_data(data: PackedByteArray, header: Dictionary, reliable: bool) -> void:
	_reader.big_endian = true
	_reader.data_array = data
	_reader.seek(OnlineProtocol.payload_offset(reliable))
	var message := _reader.get_u8()
	var sender := int(header["slot"])
	if OnlineProtocol.is_gameplay(message):
		if _reader.get_u32() != rally_id:
			return
	match message:
		OnlineProtocol.MessageType.ACK:
			_channel.acknowledge(_reader.get_u32())
		OnlineProtocol.MessageType.PADDLE:
			var seq := int(header["seq"])
			if _last_paddle_seq >= 0 and not OnlineReliableChannel.newer(seq, _last_paddle_seq):
				return
			_last_paddle_seq = seq
			OnlineProtocol.read_paddle(_reader, _paddle_data)
			_paddle_data["slot"] = sender
			paddle_received.emit(_paddle_data)
		OnlineProtocol.MessageType.HIT:
			var hit := OnlineProtocol.read_hit(_reader)
			hit["slot"] = sender
			hit["rally_id"] = rally_id
			hit_received.emit(hit)
		OnlineProtocol.MessageType.HIT_ACK:
			hit_acknowledged.emit(_reader.get_u32())
		OnlineProtocol.MessageType.BALL:
			var stroke := _reader.get_u32()
			var hitter := _reader.get_u8()
			OnlineProtocol.read_ball(_reader, _ball_data)
			_ball_data["stroke_id"] = stroke
			_ball_data["hitter"] = hitter
			_ball_data["slot"] = sender
			ball_packets_received += 1
			if ball_packets_received == 1 or ball_packets_received % 30 == 0:
				_diag("BALL_RX", "count=%d stroke=%d hitter=%d sender=%d pos=%s sim_time=%d %s" % [
					ball_packets_received, stroke, hitter, sender, _ball_data["position"],
					int(_ball_data["sim_time"]), _state_text()])
			ball_received.emit(_ball_data)
		OnlineProtocol.MessageType.EVENT:
			var event := OnlineProtocol.read_event(_reader)
			event["slot"] = sender
			event_received.emit(event)
		OnlineProtocol.MessageType.MATCH:
			var seq := int(header["seq"])
			if _last_match_seq >= 0 and not OnlineReliableChannel.newer(seq, _last_match_seq):
				return
			_last_match_seq = seq
			var state := OnlineProtocol.read_match(_reader, _match_data)
			if int(state["phase"]) > OnlineProtocol.Phase.PAUSED or int(state["server"]) > 1:
				return
			rally_id = int(state["rally_id"])
			# A MATCH snapshot queued before PEER_JOINED/LEFT can arrive after
			# the control packet under jitter/reordering. Only let a snapshot
			# newer than the last explicit peer event change presence.
			if _last_peer_event_seq < 0 or OnlineReliableChannel.newer(seq, _last_peer_event_seq):
				_set_peer_present(bool(state["peer_mask"] & (1 << (1 - local_slot))))
			state["slot"] = OnlineProtocol.SERVER_SLOT
			state["seq"] = seq
			match_received.emit(state)
		OnlineProtocol.MessageType.READY:
			ready_received.emit(sender)
		OnlineProtocol.MessageType.PEER_PING:
			var stamp := _reader.get_u64()
			var reply := _begin_message(OnlineProtocol.MessageType.PEER_PONG, false)
			reply.put_u64(stamp)
			_finish_message(reply, false)
		OnlineProtocol.MessageType.PEER_PONG:
			var echoed := _reader.get_u64()
			if echoed <= 0 or not _take_stamp(_peer_ping_stamps, echoed):
				return
			var sample := float(Time.get_ticks_usec() - echoed) / 1000.0
			var previous := rtt_ms
			rtt_ms = sample if rtt_ms <= 0.0 else lerpf(rtt_ms, sample, 0.25)
			jitter_ms = lerpf(jitter_ms, absf(sample - previous), 0.20)
			rtt_updated.emit(rtt_ms, jitter_ms)
		OnlineProtocol.MessageType.VOICE:
			var seq := _reader.get_u32()
			if _last_voice_seq >= 0 and not OnlineReliableChannel.newer(seq, _last_voice_seq):
				voice_packets_dropped += 1
				if voice_packets_dropped == 1 or voice_packets_dropped % 100 == 0:
					_diag("VOICE_RX_DROP", "seq=%d last_seq=%d dropped=%d %s" % [
						seq, _last_voice_seq, voice_packets_dropped, _state_text()])
				return
			if _last_voice_seq >= 0:
				var expected := OnlineReliableChannel.advance(_last_voice_seq)
				if seq != expected:
					var missing := (seq - expected) & 0xFFFFFFFF
					voice_packets_missing += missing
					_diag("VOICE_GAP", "seq=%d expected=%d missing=%d total_missing=%d %s" % [
						seq, expected, missing, voice_packets_missing, _state_text()])
			_last_voice_seq = seq
			var voice_payload: PackedByteArray = _reader.get_data(_reader.get_available_bytes())[1]
			voice_packets_received += 1
			voice_bytes_received += voice_payload.size()
			if voice_packets_received == 1 or voice_packets_received % 100 == 0:
				_diag("VOICE_RX", "seq=%d size=%d total=%d bytes=%d %s" % [
					seq, voice_payload.size(), voice_packets_received, voice_bytes_received, _state_text()])
			voice_received.emit(voice_payload, seq)


func _send_ack(seq: int) -> void:
	OnlineProtocol.reset_packet(_ack_tx, OnlineProtocol.PacketType.DATA,
			local_slot, room_code, _next_seq())
	_ack_tx.put_u8(OnlineProtocol.MessageType.ACK)
	_ack_tx.put_u32(seq)
	_flush(_ack_tx)


func _begin_message(message: int, reliable: bool) -> StreamPeerBuffer:
	_pending_seq = _next_seq()
	OnlineProtocol.reset_packet(_tx, OnlineProtocol.PacketType.DATA, local_slot, room_code,
			_pending_seq, OnlineProtocol.FLAG_RELIABLE if reliable else OnlineProtocol.FLAG_SNAPSHOT)
	if reliable:
		_tx.put_u32(_channel.next_order())
	_tx.put_u8(message)
	if OnlineProtocol.is_gameplay(message):
		_tx.put_u32(rally_id)
	return _tx


func _finish_message(packet: StreamPeerBuffer, reliable: bool) -> void:
	packet.resize(packet.get_position())
	var data := packet.data_array
	if reliable:
		_channel.track(_pending_seq, data, Time.get_ticks_usec())
	_send_bytes(data)


func send_paddle(pose: Transform3D, linear: Vector3, angular: Vector3, valid: bool = true) -> void:
	if not connected:
		return
	var packet := _begin_message(OnlineProtocol.MessageType.PADDLE, false)
	OnlineProtocol.write_paddle(packet, pose, linear, angular, valid)
	_finish_message(packet, false)


func send_ball(position: Vector3, velocity: Vector3, spin: Vector3, sim_time: int,
		stroke_id: int = 0, hitter: int = 0) -> void:
	if not connected:
		if _diag_enabled:
			_diag("BALL_TX_DROP", "stroke=%d hitter=%d pos=%s %s" % [stroke_id, hitter, position, _state_text()])
		return
	var packet := _begin_message(OnlineProtocol.MessageType.BALL, false)
	packet.put_u32(stroke_id)
	packet.put_u8(hitter)
	OnlineProtocol.write_ball(packet, position, velocity, spin, sim_time)
	var packet_seq := _pending_seq
	_finish_message(packet, false)
	ball_packets_sent += 1
	if ball_packets_sent == 1 or ball_packets_sent % 30 == 0:
		_diag("BALL_TX", "count=%d seq=%d rally=%d stroke=%d hitter=%d pos=%s vel=%s sim_time=%d %s" % [
			ball_packets_sent, packet_seq, rally_id, stroke_id, hitter, position, velocity,
			sim_time, _state_text()])


func send_hit(stroke_id: int, sim_time: int, position: Vector3, velocity: Vector3,
		spin: Vector3, contact: Vector3, normal: Vector3) -> void:
	if not connected:
		return
	var packet := _begin_message(OnlineProtocol.MessageType.HIT, true)
	OnlineProtocol.write_hit(packet, stroke_id, sim_time, position, velocity, spin, contact, normal)
	_finish_message(packet, true)


func send_hit_ack(stroke_id: int) -> void:
	if not connected:
		return
	var packet := _begin_message(OnlineProtocol.MessageType.HIT_ACK, true)
	packet.put_u32(stroke_id)
	_finish_message(packet, true)


func send_event(kind: int, side: int, position: Vector3, speed: float,
		normal: Vector3 = Vector3.ZERO) -> void:
	if not connected:
		return
	var packet := _begin_message(OnlineProtocol.MessageType.EVENT, true)
	OnlineProtocol.write_event(packet, kind, side, position, speed, normal)
	_finish_message(packet, true)


func send_ready(wins: int = 1) -> void:
	if not connected:
		return
	var packet := _begin_message(OnlineProtocol.MessageType.READY, true)
	packet.put_u8(clampi(wins, 1, 4))
	_finish_message(packet, true)


func send_voice(payload: PackedByteArray) -> void:
	if not connected or payload.size() != OnlineProtocol.VOICE_PAYLOAD_BYTES:
		if _diag_enabled:
			_diag("VOICE_TX_DROP", "connected=%s size=%d expected=%d %s" % [
				connected, payload.size(), OnlineProtocol.VOICE_PAYLOAD_BYTES, _state_text()])
		return
	_voice_seq = OnlineReliableChannel.advance(_voice_seq)
	var packet := _begin_message(OnlineProtocol.MessageType.VOICE, false)
	packet.put_u32(_voice_seq)
	packet.put_data(payload)
	_finish_message(packet, false)
	voice_packets_sent += 1
	voice_bytes_sent += payload.size()
	if voice_packets_sent == 1 or voice_packets_sent % 100 == 0:
		_diag("VOICE_TX", "seq=%d size=%d total=%d bytes=%d %s" % [
			_voice_seq, payload.size(), voice_packets_sent, voice_bytes_sent, _state_text()])
