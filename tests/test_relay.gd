class_name TestRelay
extends RefCounted

# Spawns the real Node.js relay (relay/dist/server.js) for headless suites, so
# tests always exercise the shipped server instead of an in-engine stand-in.
#
#   var relay := TestRelay.new()
#   if relay.start():  ... relay.port ...  relay.stop()
#
# The relay is told a concrete port and starts listening within milliseconds;
# clients already retry their CREATE/JOIN handshake every 500 ms, so a datagram
# sent before the socket is ready is simply retried instead of failing.

const PORT_BASE := 32_100
const PORT_SPAN := 900
const ATTEMPTS := 4
const READY_TIMEOUT_US := 10_000_000
const READY_PROBE_ROOM := 4242

var port := 0
var pid := -1
var script_path := ""


func start() -> bool:
	var script := ProjectSettings.globalize_path("res://relay/dist/server.js")
	if not FileAccess.file_exists(script):
		push_error("TestRelay: relay/dist/server.js is missing; run `cd relay && npm ci && npm run build`")
		return false
	script_path = script
	var node := OS.get_environment("PINGPONG_NODE")
	if node.is_empty():
		node = "node"
	# Derive the port range from the process id so two suites (or a lingering
	# relay from a crashed run) do not fight over the same sockets.
	var base := OS.get_process_id() * 37 + int(Time.get_ticks_usec() / 1_000_000.0)
	for attempt in range(ATTEMPTS * 2):
		var candidate := PORT_BASE + (base + attempt * 137) % PORT_SPAN
		# Bind-probe first: a port already taken by a lingering relay would make
		# our own child exit with EADDRINUSE while the probe still answers.
		var probe := PacketPeerUDP.new()
		var available := probe.bind(candidate, "127.0.0.1") == OK
		probe.close()
		if not available:
			continue
		var child := OS.create_process(node,
				PackedStringArray([script, "--port=%d" % candidate, "--bind=127.0.0.1"]))
		if child <= 0:
			continue
		pid = child
		port = candidate
		if _wait_listening() and OS.is_process_running(pid):
			return true
		# A relay already holding this port can answer the probe even though our
		# own child died with EADDRINUSE; only a live child counts as a start.
		stop()
	push_error("TestRelay: could not start 'node %s' on %s (is Node.js installed?)" % [
		script, PORT_BASE])
	return false


func stop() -> void:
	if pid > 0:
		OS.kill(pid)
		pid = -1


# JOIN for a room that cannot exist makes the relay answer with ERROR as soon as
# its socket is bound, without creating any room state. Retrying this probe turns
# Node's process/bind latency into a hard readiness guarantee for the suites.
func _wait_listening() -> bool:
	var probe := PacketPeerUDP.new()
	if probe.bind(0, "127.0.0.1") != OK:
		probe.close()
		return false
	probe.set_dest_address("127.0.0.1", port)
	var packet := OnlineProtocol.make_packet(
			OnlineProtocol.PacketType.JOIN, 0, READY_PROBE_ROOM, 1)
	packet.resize(packet.get_position())
	var payload := packet.data_array
	var deadline := Time.get_ticks_usec() + READY_TIMEOUT_US
	while Time.get_ticks_usec() < deadline:
		probe.put_packet(payload)
		var spin := Time.get_ticks_usec() + 100_000
		while Time.get_ticks_usec() < spin:
			if probe.get_available_packet_count() > 0:
				var reply := probe.get_packet()
				probe.close()
				return reply.size() >= OnlineProtocol.HEADER_SIZE
			OS.delay_msec(5)
	probe.close()
	return false
