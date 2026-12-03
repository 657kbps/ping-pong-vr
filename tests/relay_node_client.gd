extends SceneTree

# Headless client used by tests/relay_node_test.py to prove the Node.js relay
# (relay/dist/server.js) speaks PPV3 exactly like a production client expects.
# Relay endpoint comes from PINGPONG_RELAY (host:port); the host room is
# assigned by the relay, exactly like the menu's create-room path.

const CHECK_LABEL := "RELAY NODE CLIENT RESULT"

var _checks := 0
var _failures := 0
var _host: OnlineSession
var _guest: OnlineSession
var _host_match := [false]
var _guest_match := [false]


func _initialize() -> void:
	call_deferred("_run")


func _check(condition: bool, label: String) -> void:
	_checks += 1
	if condition:
		print("PASS: ", label)
	else:
		_failures += 1
		printerr("FAIL: ", label)


func _wait_until(predicate: Callable, max_frames: int = 900) -> bool:
	for _i in range(max_frames):
		if bool(predicate.call()):
			return true
		await process_frame
	return bool(predicate.call())


func _run() -> void:
	var endpoint := OnlineSecurity.parse_endpoint(
			OS.get_environment("PINGPONG_RELAY"), OnlineSecurity.DEFAULT_PORT)
	_host = OnlineSession.new()
	_guest = OnlineSession.new()
	root.add_child(_host)
	root.add_child(_guest)
	_guest.match_received.connect(func(_data: Dictionary):
		_guest_match[0] = true)
	_host.match_received.connect(func(_data: Dictionary):
		_host_match[0] = true)

	_check(_host.create_room(str(endpoint["host"]), int(endpoint["port"])),
			"host starts a UDP session against the Node.js relay")
	_check(await _wait_until(func(): return _host.connected \
			and _host.room_code >= 1000 and _host.room_code <= 9999, 600),
			"Node.js relay assigns a four-digit room over CREATE")
	_check(_host.local_slot == 0, "host is assigned slot 0")
	var assigned_room: int = _host.room_code

	_check(_guest.join_room(str(endpoint["host"]), int(endpoint["port"]), assigned_room),
			"guest starts a UDP session against the Node.js relay")
	_check(await _wait_until(func():
			return _guest.connected and _guest.local_slot == 1 and _host.peer_connected, 600),
			"Node.js relay joins the guest as slot 1 and notifies the host")

	_host.send_ready(1)
	_guest.send_ready(1)
	_check(await _wait_until(func(): return _host_match[0] and _guest_match[0], 600),
			"Node.js MatchAuthority broadcasts MATCH snapshots to both peers")
	_check(await _wait_until(func(): return _host.rtt_ms >= 0.0 and _host.relay_rtt_ms > 0.0, 600),
			"Node.js relay answers PING with PONG for relay RTT")
	_check(_host.packets_sent > 0 and _guest.packets_received > 0,
			"Node.js relay forwards traffic in both directions")

	_guest.close()
	_check(await _wait_until(func(): return not _host.peer_connected, 600),
			"explicit LEAVE from the guest is reported to the host")

	_host.close()
	await process_frame
	print("%s: %d checks, %d failures" % [CHECK_LABEL, _checks, _failures])
	quit(1 if _failures else 0)
