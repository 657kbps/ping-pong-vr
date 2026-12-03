class_name OnlineProtocol
extends RefCounted

# Compact UDP wire format shared by the relay client and the local relay.
# PPV3 CREATE packets omit the room field entirely; all other packets use the
# room-bearing 17-byte header. Reliable streams are hop-local, and gameplay
# carries a rally/segment identity to reject stale datagrams.

const MAGIC := 0x50505633 # "PPV3"
const HEADER_SIZE := 17
const CREATE_HEADER_SIZE := 15
const MAX_PACKET_SIZE := 1200
const SERVER_SLOT := 2
const RELIABLE_ORDER_SIZE := 4

# Voice wire format: 16 kHz mono, 20 ms frames. IMA ADPCM is 163 bytes per
# 320-sample frame; the payload carries the current frame plus the previous
# frame so the receiver can recover one lost datagram (FEC).
const VOICE_ADPCM_BYTES := 163
const VOICE_PAYLOAD_BYTES := 1 + VOICE_ADPCM_BYTES * 2
const VOICE_LEGACY_BYTES := 640

const FLAG_RELIABLE := 1
const FLAG_SNAPSHOT := 2

enum PacketType {
	CREATE = 1,
	JOIN = 2,
	ROOM = 3,
	PEER_JOINED = 4,
	PEER_LEFT = 5,
	DATA = 6,
	PING = 7,
	PONG = 8,
	LEAVE = 9,
	ERROR = 10,
	RECONNECT = 11,
	LIST = 12,
	ROOM_LIST = 13,
}

enum MessageType {
	ACK = 1,
	PADDLE = 20,
	HIT = 21,
	BALL = 22,
	EVENT = 23,
	MATCH = 24,
	READY = 26,
	VOICE = 29,
	HIT_ACK = 30,
	PEER_PING = 31,
	PEER_PONG = 32,
}

enum BallEvent {
	TABLE_BOUNCE = 1,
	TABLE_EDGE = 2,
	NET = 3,
	FLOOR = 4,
	OUT = 5,
}

# Match phase and point reason are authoritative on the relay and mirrored by
# the client. They are wire values, so they live next to the packet enums.
enum Phase {
	WAITING,
	WELCOME,
	WAITING_SERVE,
	RALLY,
	POINT,
	GAME_OVER,
	PAUSED,
}

enum Reason {
	NONE,
	ILLEGAL_SERVE,
	SERVE_FAULT,
	OWN_SIDE,
	DOUBLE_BOUNCE,
	EDGE_OUT,
	RECEIVER_MISS,
	BALL_OUT,
	LET_NET,
	RECONNECT,
	FORFEIT,
	DOUBLE_HIT,
	VOLLEY,
	RALLY_TIMEOUT,
}

const ERROR_ROOM_NOT_FOUND := 1
const ERROR_ROOM_FULL := 2
const ERROR_RECONNECT_EXPIRED := 4
const ERROR_CONNECT_TIMEOUT := 5
const ERROR_MATCH_OVER := 6
const ERROR_WRONG_PASSWORD := 7

const MAX_PASSWORD_LENGTH := 16
const ROOM_LIST_ENTRY_BYTES := 4


static func make_packet(packet_type: int, slot: int, room: int, seq: int,
		flags: int = 0, ack: int = 0) -> StreamPeerBuffer:
	var packet := StreamPeerBuffer.new()
	if packet_type == PacketType.CREATE:
		reset_create_packet(packet, slot, seq)
	else:
		reset_packet(packet, packet_type, slot, room, seq, flags, ack)
	return packet


static func reset_create_packet(packet: StreamPeerBuffer, slot: int, seq: int) -> void:
	# CREATE is the only PPV3 control packet without a room field: the relay
	# allocates the room after receiving this packet.
	packet.big_endian = true
	packet.seek(0)
	packet.put_u32(MAGIC)
	packet.put_u8(PacketType.CREATE)
	packet.put_u8(slot)
	packet.put_u32(seq)
	packet.put_u8(0)
	packet.put_u32(0)


static func reset_packet(packet: StreamPeerBuffer, packet_type: int, slot: int,
		room: int, seq: int, flags: int = 0, ack: int = 0) -> void:
	packet.big_endian = true
	packet.seek(0)
	packet.put_u32(MAGIC)
	packet.put_u8(packet_type)
	packet.put_u8(slot)
	packet.put_u16(room)
	packet.put_u32(seq)
	packet.put_u8(flags)
	packet.put_u32(ack)


static func parse_header(data: PackedByteArray, target: Dictionary = {},
		reader: StreamPeerBuffer = null) -> Dictionary:
	if data.size() < CREATE_HEADER_SIZE or data.size() > MAX_PACKET_SIZE:
		target.clear()
		return target
	var packet := reader if reader != null else StreamPeerBuffer.new()
	packet.big_endian = true
	packet.data_array = data
	packet.seek(0)
	if packet.get_u32() != MAGIC:
		target.clear()
		return target
	var packet_type := packet.get_u8()
	target["type"] = packet_type
	target["slot"] = packet.get_u8()
	if packet_type == PacketType.CREATE:
		if data.size() < CREATE_HEADER_SIZE:
			target.clear()
			return target
		target["room"] = 0
		target["seq"] = packet.get_u32()
		target["flags"] = packet.get_u8()
		target["ack"] = packet.get_u32()
		return target
	if data.size() < HEADER_SIZE:
		target.clear()
		return target
	target["room"] = packet.get_u16()
	target["seq"] = packet.get_u32()
	target["flags"] = packet.get_u8()
	target["ack"] = packet.get_u32()
	return target


static func payload_offset(reliable: bool) -> int:
	return HEADER_SIZE + (RELIABLE_ORDER_SIZE if reliable else 0)


static func is_gameplay(message: int) -> bool:
	return message == MessageType.HIT or message == MessageType.BALL or message == MessageType.EVENT or message == MessageType.HIT_ACK


static func valid_message(message: int, reliable: bool, size: int) -> bool:
	# Validate exact wire lengths before any StreamPeerBuffer read. Neither the
	# server nor clients may act on a truncated/default-filled physics event.
	match message:
		MessageType.ACK:
			return not reliable and size == 4
		MessageType.PADDLE:
			return not reliable and size == 53
		MessageType.HIT:
			return reliable and size == 4 + 72
		MessageType.BALL:
			return not reliable and size == 4 + 4 + 1 + 44
		MessageType.EVENT:
			return reliable and size == 4 + 30
		MessageType.MATCH:
			return size == 23
		MessageType.READY:
			return reliable and size == 1
		MessageType.HIT_ACK:
			return reliable and size == 8
		MessageType.PEER_PING, MessageType.PEER_PONG:
			return not reliable and size == 8
		MessageType.VOICE:
			return not reliable and (size == 4 + VOICE_PAYLOAD_BYTES
					or size == 4 + VOICE_LEGACY_BYTES)
	return false


static func make_data(slot: int, room: int, seq: int, message_type: int,
		flags: int = 0, ack: int = 0) -> StreamPeerBuffer:
	var packet := make_packet(PacketType.DATA, slot, room, seq, flags, ack)
	packet.put_u8(message_type)
	return packet


static func make_reliable(slot: int, room: int, seq: int, ack: int = 0) -> StreamPeerBuffer:
	return make_packet(PacketType.DATA, slot, room, seq, FLAG_RELIABLE, ack)


static func write_vec3(packet: StreamPeerBuffer, value: Vector3) -> void:
	packet.put_float(value.x)
	packet.put_float(value.y)
	packet.put_float(value.z)


static func read_vec3(packet: StreamPeerBuffer) -> Vector3:
	return Vector3(packet.get_float(), packet.get_float(), packet.get_float())


static func write_quat(packet: StreamPeerBuffer, value: Quaternion) -> void:
	packet.put_float(value.x)
	packet.put_float(value.y)
	packet.put_float(value.z)
	packet.put_float(value.w)


static func read_quat(packet: StreamPeerBuffer) -> Quaternion:
	return Quaternion(packet.get_float(), packet.get_float(), packet.get_float(),
			packet.get_float()).normalized()


static func write_transform(packet: StreamPeerBuffer, value: Transform3D) -> void:
	write_vec3(packet, value.origin)
	write_quat(packet, value.basis.get_rotation_quaternion())


static func read_transform(packet: StreamPeerBuffer) -> Transform3D:
	var origin := read_vec3(packet)
	var rotation := read_quat(packet)
	return Transform3D(Basis(rotation), origin)


static func write_paddle(packet: StreamPeerBuffer, pose: Transform3D, linear: Vector3,
		angular: Vector3, valid: bool = true) -> void:
	write_transform(packet, pose)
	write_vec3(packet, linear)
	write_vec3(packet, angular)
	packet.put_u8(1 if valid else 0)


static func read_paddle(packet: StreamPeerBuffer, target: Dictionary = {}) -> Dictionary:
	var origin := read_vec3(packet)
	var rotation := Quaternion(packet.get_float(), packet.get_float(),
			packet.get_float(), packet.get_float())
	var linear := read_vec3(packet)
	var angular := read_vec3(packet)
	var valid := packet.get_u8() != 0
	var unit_rotation := rotation.is_finite() \
			and absf(rotation.length_squared() - 1.0) <= 0.02
	var sane := origin.is_finite() and linear.is_finite() and angular.is_finite() \
			and unit_rotation
	target["pose"] = Transform3D(Basis(rotation.normalized() if unit_rotation else Quaternion.IDENTITY), origin)
	target["linear"] = linear
	target["angular"] = angular
	target["valid"] = valid and sane
	return target


static func valid_paddle_pose(pose: Transform3D, linear: Vector3, angular: Vector3) -> bool:
	var rotation := pose.basis.get_rotation_quaternion()
	return pose.origin.is_finite() and linear.is_finite() and angular.is_finite() \
			and rotation.is_finite() and absf(rotation.length_squared() - 1.0) <= 0.02


static func write_ball(packet: StreamPeerBuffer, position: Vector3, velocity: Vector3,
		spin: Vector3, sim_time: int) -> void:
	packet.put_u64(sim_time)
	write_vec3(packet, position)
	write_vec3(packet, velocity)
	write_vec3(packet, spin)


static func read_ball(packet: StreamPeerBuffer, target: Dictionary = {}) -> Dictionary:
	target["sim_time"] = packet.get_u64()
	target["position"] = read_vec3(packet)
	target["velocity"] = read_vec3(packet)
	target["spin"] = read_vec3(packet)
	return target


static func write_hit(packet: StreamPeerBuffer, stroke_id: int, sim_time: int,
		position: Vector3, velocity: Vector3, spin: Vector3,
		contact: Vector3, normal: Vector3) -> void:
	packet.put_u32(stroke_id)
	packet.put_u64(sim_time)
	write_vec3(packet, position)
	write_vec3(packet, velocity)
	write_vec3(packet, spin)
	write_vec3(packet, contact)
	write_vec3(packet, normal)


static func read_hit(packet: StreamPeerBuffer) -> Dictionary:
	var stroke_id := packet.get_u32()
	var sim_time := packet.get_u64()
	return {"stroke_id": stroke_id, "sim_time": sim_time,
		"position": read_vec3(packet), "velocity": read_vec3(packet),
		"spin": read_vec3(packet), "contact": read_vec3(packet),
		"normal": read_vec3(packet)}


# Shared sanity gate for remote HIT/BALL state. The relay also validates the
# same wire fields; validating again on the receiver keeps a forged or buggy
# peer from teleporting the ball across the arena or injecting NaN velocities.
static func valid_ball_state(position: Vector3, velocity: Vector3, spin: Vector3) -> bool:
	return position.is_finite() and velocity.is_finite() and spin.is_finite() \
			and absf(position.x) <= GameConstants.ROOM_HALF_X + 4.0 \
			and absf(position.z) <= GameConstants.ROOM_HALF_Z + 4.0 \
			and position.y >= -3.0 and position.y <= 6.0 \
			and velocity.length() <= GameConstants.BALL_MAX_SPEED + 0.5 \
			and spin.length() <= GameConstants.BALL_MAX_SPIN + 1.0


static func write_event(packet: StreamPeerBuffer, kind: int, side: int,
		position: Vector3, speed: float, normal: Vector3 = Vector3.ZERO) -> void:
	packet.put_u8(kind)
	packet.put_u8(side & 0xFF)
	write_vec3(packet, position)
	packet.put_float(speed)
	write_vec3(packet, normal)


static func read_event(packet: StreamPeerBuffer) -> Dictionary:
	var kind := packet.get_u8()
	var side := packet.get_u8()
	if side > 127:
		side -= 256
	return {"kind": kind, "side": side, "position": read_vec3(packet),
		"speed": packet.get_float(), "normal": read_vec3(packet)}


static func write_match(packet: StreamPeerBuffer, phase: int, server: int,
		scores: Array, games: Array, rally_id: int, reason: int,
		server_time: int, games_to_win: int = 1, peer_mask: int = 3) -> void:
	packet.put_u8(phase)
	packet.put_u8(server)
	packet.put_u16(scores[0])
	packet.put_u16(scores[1])
	packet.put_u8(games[0])
	packet.put_u8(games[1])
	packet.put_u32(rally_id)
	packet.put_u8(reason)
	packet.put_u8(clampi(games_to_win, 1, 4))
	packet.put_u64(server_time)
	packet.put_u8(peer_mask)


static func read_match(packet: StreamPeerBuffer, target: Dictionary = {}) -> Dictionary:
	if not target.has("scores"):
		target["scores"] = [0, 0]
		target["games"] = [0, 0]
	target["phase"] = packet.get_u8()
	target["server"] = packet.get_u8()
	target["scores"][0] = packet.get_u16()
	target["scores"][1] = packet.get_u16()
	target["games"][0] = packet.get_u8()
	target["games"][1] = packet.get_u8()
	target["rally_id"] = packet.get_u32()
	target["reason"] = packet.get_u8()
	target["games_to_win"] = packet.get_u8()
	target["server_time"] = packet.get_u64()
	target["peer_mask"] = packet.get_u8()
	return target


static func write_string8(packet: StreamPeerBuffer, value: String) -> void:
	var bytes := value.to_utf8_buffer()
	packet.put_u8(mini(bytes.size(), 255))
	packet.put_data(bytes.slice(0, mini(bytes.size(), 255)))


static func read_string8(packet: StreamPeerBuffer) -> String:
	if packet.get_available_bytes() < 1:
		return ""
	var length := packet.get_u8()
	if length == 0 or packet.get_available_bytes() < length:
		return ""
	var result := packet.get_data(length)
	return (result[1] as PackedByteArray).get_string_from_utf8()


# ROOM_LIST body: u16 count, then count entries of
# u16 room code + u8 flags (bit 0 = password) + u8 connected players.
static func read_room_list(packet: StreamPeerBuffer) -> Array:
	if packet.get_available_bytes() < 2:
		return []
	var count := packet.get_u16()
	if packet.get_available_bytes() < count * ROOM_LIST_ENTRY_BYTES:
		return []
	var rooms: Array = []
	for _index in range(count):
		var code := packet.get_u16()
		var flags := packet.get_u8()
		var players := packet.get_u8()
		if code < 1000 or code > 9999:
			continue
		rooms.append({"code": code, "has_password": (flags & 1) != 0,
			"players": players})
	return rooms
