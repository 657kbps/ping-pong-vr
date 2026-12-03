class_name OnlineReliableChannel
extends RefCounted

# One ordered stream per UDP connection and direction. ACKs terminate at the
# next hop; a lost downstream ACK can never apply an upstream event twice.
signal delivered(data: PackedByteArray)
signal ack_required(packet_seq: int)
signal retransmit(data: PackedByteArray)

const WINDOW := 256
const RETRY_US := 120_000
const TIMEOUT_US := 8_000_000

var send_order := 0
var receive_order := 1
var failed := false
var pending: Dictionary = {}
var _inbox: Dictionary = {}


func reset() -> void:
	send_order = 0
	receive_order = 1
	failed = false
	pending.clear()
	_inbox.clear()


func next_order() -> int:
	send_order = advance(send_order)
	return send_order


static func advance(value: int) -> int:
	return 1 if value == 0xFFFFFFFF else value + 1


static func newer(value: int, previous: int) -> bool:
	var distance := (value - previous) & 0xFFFFFFFF
	return distance > 0 and distance < 0x80000000


func track(seq: int, data: PackedByteArray, now: int) -> void:
	if pending.size() >= WINDOW:
		failed = true
		return
	pending[seq] = {"data": data, "started": now, "next": now + RETRY_US}


func acknowledge(seq: int) -> void:
	pending.erase(seq)


func receive(data: PackedByteArray, seq: int, order: int) -> void:
	if order == 0:
		return
	if order != receive_order and not newer(order, receive_order):
		ack_required.emit(seq)
		return
	if order != receive_order and ((order - receive_order) & 0xFFFFFFFF) >= WINDOW:
		return # Do not ACK data we cannot retain.
	ack_required.emit(seq)
	if order != receive_order:
		if not _inbox.has(order):
			_inbox[order] = data
		return
	receive_order = advance(receive_order)
	delivered.emit(data)
	while _inbox.has(receive_order):
		var next: PackedByteArray = _inbox[receive_order]
		_inbox.erase(receive_order)
		receive_order = advance(receive_order)
		delivered.emit(next)


func poll(now: int) -> void:
	for seq in pending:
		var record: Dictionary = pending[seq]
		if now - int(record["started"]) >= TIMEOUT_US:
			failed = true
			return # Never silently drop a gap and strand the ordered stream.
		if now >= int(record["next"]):
			record["next"] = now + RETRY_US
			retransmit.emit(record["data"])
