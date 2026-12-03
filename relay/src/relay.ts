/**
 * Plain-UDP relay: room lifecycle, reliable stream termination, gameplay
 * forwarding and authoritative MATCH broadcast. Traffic is neither encrypted
 * nor authenticated, so the port must stay on a trusted network.
 */

import crypto from 'node:crypto';
import type { RemoteInfo } from 'node:dgram';
import dgram from 'node:dgram';
import { isSlot, MatchAuthority, otherSlot, Phase, type Slot } from './match.js';
import {
    CREATE_HEADER_SIZE,
    ErrorReason,
    Flag,
    HEADER_SIZE,
    type Header,
    isGameplay,
    MAX_PACKET_SIZE,
    MAX_PASSWORD_BYTES,
    MAX_ROOM_LIST_ENTRIES,
    MessageType,
    PacketType,
    parseHeader,
    payloadOffset,
    ROOM_LIST_ENTRY_BYTES,
    readEvent,
    readHit,
    readString8,
    SERVER_SLOT,
    validBall,
    validMessage,
    validPaddle,
    writeHeader,
    writeString8,
} from './protocol.js';
import { newer, ReliableChannel } from './reliable.js';

export const DEFAULT_PORT = 31_234;

const MAX_ROOMS = 4096;
/** At most two live connections per room, plus headroom for handshakes. */
const MAX_CONNECTIONS = MAX_ROOMS * 2;
/** Clients send a PING heartbeat every second; three missed beats mean gone. */
export const HEARTBEAT_INTERVAL_US = 1_000_000;
export const PEER_TIMEOUT_US = 3 * HEARTBEAT_INTERVAL_US;
const RECONNECT_GRACE_US = 45_000_000;
const MATCH_SEND_INTERVAL_US = 200_000;
const CLEANUP_INTERVAL_US = 1_000_000;

interface PeerState {
    token: string;
    peer: Connection | null;
    connected: boolean;
    lastUs: number;
    disconnectedUs: number;
}

interface RoomState {
    readonly authority: MatchAuthority;
    readonly peers: [PeerState, PeerState];
    readonly createdUs: number;
    /** Empty string means the room is open; never logged or echoed in ROOM. */
    readonly password: string;
    lastMatchUs: number;
}

interface Connection {
    readonly key: string;
    readonly remote: RemoteInfo;
    room: number;
    slot: number;
    lastUs: number;
    readonly snapshots: Map<number, number>;
    readonly channel: ReliableChannel;
}

export interface RelayOptions {
    port?: number;
    bind?: string;
    maxConnections?: number;
    /** Optional owner process id; the relay exits when that process disappears. */
    parentPid?: number;
}

export function nowUs(): number {
    return Number(process.hrtime.bigint() / 1000n);
}

function newPeer(token: string): PeerState {
    return { token, peer: null, connected: false, lastUs: 0, disconnectedUs: 0 };
}

function readPassword(data: Buffer, headerSize: number): string {
    const value = readString8(data, headerSize);
    if (value === '') {
        return '';
    }
    return Buffer.from(value, 'utf8').subarray(0, MAX_PASSWORD_BYTES).toString('utf8');
}

export class RelayServer {
    port: number;
    readonly bindAddress: string;

    readonly #rooms = new Map<number, RoomState>();
    readonly #connections = new Map<string, Connection>();
    readonly #maxConnections: number;
    #socket: dgram.Socket | null = null;
    #timer: NodeJS.Timeout | null = null;
    #seq = 0;
    #nextCleanupUs = 0;
    #lastPhaseUs = 0;
    #wakeups = 0;
    #rescanQueued = false;

    constructor(options: RelayOptions = {}) {
        this.port = options.port ?? DEFAULT_PORT;
        this.bindAddress = options.bind ?? '0.0.0.0';
        this.#maxConnections = options.maxConnections ?? MAX_CONNECTIONS;
    }

    get roomCount(): number {
        return this.#rooms.size;
    }

    get connectionCount(): number {
        return this.#connections.size;
    }

    /** Timer wakeups since start; stays 0 while there is nothing to wait for. */
    get wakeups(): number {
        return this.#wakeups;
    }

    async start(): Promise<number> {
        return new Promise<number>((resolve, reject) => {
            const socket = dgram.createSocket('udp4');
            this.#socket = socket;
            socket.on('error', (error: Error) => {
                console.error('RELAY_ERROR', JSON.stringify({ error: error.message }));
                reject(error);
            });
            socket.on('message', (data: Buffer, remote: RemoteInfo) => {
                this.#onDatagram(data, remote);
            });
            socket.bind(this.port, this.bindAddress, () => {
                this.port = socket.address().port;
                this.#lastPhaseUs = nowUs();
                this.#nextCleanupUs = this.#lastPhaseUs + CLEANUP_INTERVAL_US;
                this.#schedule();
                console.log(
                    'RELAY_SERVER_READY',
                    JSON.stringify({
                        bind: this.bindAddress,
                        port: this.port,
                        tls: 'none',
                    }),
                );
                resolve(this.port);
            });
        });
    }

    stop(): void {
        if (this.#timer) {
            clearTimeout(this.#timer);
            this.#timer = null;
        }
        if (this.#socket) {
            try {
                this.#socket.close();
            } catch {
                // Already closed.
            }
            this.#socket = null;
        }
        this.#rooms.clear();
        this.#connections.clear();
    }

    #nextSeq(): number {
        this.#seq = this.#seq === 0xff_ff_ff_ff ? 1 : this.#seq + 1;
        return this.#seq;
    }

    #connection(remote: RemoteInfo): Connection | null {
        const key = `${remote.address}:${remote.port}`;
        const existing = this.#connections.get(key);
        if (existing) {
            return existing;
        }
        if (this.#connections.size >= this.#maxConnections) {
            // Bound the public UDP attack surface: unauthenticated source
            // addresses must not grow this map without limit.
            return null;
        }
        const now = nowUs();
        const connection: Connection = {
            key,
            remote,
            room: 0,
            slot: -1,
            lastUs: now,
            snapshots: new Map<number, number>(),
            channel: new ReliableChannel({
                deliver: (data) => this.#deliverReliable(connection, data),
                ackRequired: (seq) => this.#sendAck(connection, seq),
                retransmit: (data) => this.#send(connection, data),
            }),
        };
        this.#connections.set(key, connection);
        return connection;
    }

    #send(connection: Connection | null, data: Buffer): void {
        if (!(this.#socket && connection)) {
            return;
        }
        if (data.length > MAX_PACKET_SIZE) {
            console.warn('RELAY_WARN', JSON.stringify({ reason: 'oversized server packet' }));
            return;
        }
        this.#socket.send(data, connection.remote.port, connection.remote.address);
    }

    #sendAck(connection: Connection, seq: number): void {
        const body = Buffer.allocUnsafe(4);
        body.writeUInt32BE(seq >>> 0, 0);
        this.#send(
            connection,
            Buffer.concat([
                writeHeader(PacketType.DATA, SERVER_SLOT, connection.room, this.#nextSeq()),
                Buffer.from([MessageType.ACK]),
                body,
            ]),
        );
    }

    #sendRoom(
        connection: Connection,
        code: number,
        slot: number,
        token: string,
        peerPresent: boolean,
    ): void {
        const body = Buffer.allocUnsafe(9);
        body.writeUInt8(peerPresent ? 1 : 0, 0);
        body.writeBigUInt64BE(BigInt(nowUs()), 1);
        this.#send(
            connection,
            Buffer.concat([
                writeHeader(PacketType.ROOM, slot, code, this.#nextSeq()),
                writeString8(token),
                body,
            ]),
        );
    }

    #sendPong(connection: Connection, received: Buffer): void {
        const body = Buffer.allocUnsafe(8);
        received.copy(body, 0, HEADER_SIZE, HEADER_SIZE + 8);
        this.#send(
            connection,
            Buffer.concat([
                writeHeader(PacketType.PONG, SERVER_SLOT, connection.room, this.#nextSeq()),
                body,
            ]),
        );
    }

    #sendRoomList(connection: Connection): void {
        // Only advertise rooms a new guest can actually join: the host is
        // connected, the guest slot is free, and the match is not finished.
        const entries: {
            code: number;
            hasPassword: boolean;
            players: number;
            createdUs: number;
        }[] = [];
        for (const [code, room] of this.#rooms) {
            if (!room.peers[0].peer || room.peers[1].token !== '') {
                continue;
            }
            if (room.authority.phase === Phase.GAME_OVER) {
                continue;
            }
            entries.push({
                code,
                hasPassword: room.password !== '',
                // The filter above requires slot 1 to be free, so every listed
                // room has exactly the connected host.
                players: 1,
                createdUs: room.createdUs,
            });
        }
        entries.sort((left, right) => right.createdUs - left.createdUs);
        const count = Math.min(entries.length, MAX_ROOM_LIST_ENTRIES);
        const body = Buffer.allocUnsafe(2 + count * ROOM_LIST_ENTRY_BYTES);
        body.writeUInt16BE(count, 0);
        let offset = 2;
        for (let index = 0; index < count; index += 1) {
            const entry = entries[index];
            if (!entry) {
                continue;
            }
            body.writeUInt16BE(entry.code, offset);
            body.writeUInt8(entry.hasPassword ? 1 : 0, offset + 2);
            body.writeUInt8(entry.players, offset + 3);
            offset += ROOM_LIST_ENTRY_BYTES;
        }
        this.#send(
            connection,
            Buffer.concat([
                writeHeader(PacketType.ROOM_LIST, SERVER_SLOT, 0, this.#nextSeq()),
                body,
            ]),
        );
    }

    #sendError(connection: Connection, code: number, reason: number): void {
        this.#send(
            connection,
            Buffer.concat([
                writeHeader(PacketType.ERROR, 0, code, this.#nextSeq()),
                Buffer.from([reason]),
            ]),
        );
    }

    #notifyPeer(
        code: number,
        targetSlot: Slot,
        packetType: number,
        aboutSlot: number,
        graceMs: number,
    ): void {
        const room = this.#rooms.get(code);
        if (!room) {
            return;
        }
        const target = room.peers[targetSlot];
        if (!target.peer) {
            return;
        }
        const body = Buffer.allocUnsafe(13);
        body.writeUInt8(aboutSlot, 0);
        body.writeUInt32BE(graceMs >>> 0, 1);
        body.writeBigUInt64BE(BigInt(nowUs()), 5);
        this.#send(
            target.peer,
            Buffer.concat([writeHeader(packetType, aboutSlot, code, this.#nextSeq()), body]),
        );
    }

    #broadcastMatch(code: number, now: number): void {
        const room = this.#rooms.get(code);
        if (!room) {
            return;
        }
        const authority = room.authority;
        const reliable = authority.dirty;
        const mask = (room.peers[0].connected ? 1 : 0) | (room.peers[1].connected ? 2 : 0);
        for (const slot of [0, 1] as const) {
            const target = room.peers[slot];
            if (!target.peer) {
                continue;
            }
            const seq = this.#nextSeq();
            const parts: Buffer[] = [
                writeHeader(
                    PacketType.DATA,
                    SERVER_SLOT,
                    code,
                    seq,
                    reliable ? Flag.RELIABLE : Flag.SNAPSHOT,
                ),
            ];
            if (reliable) {
                const order = Buffer.allocUnsafe(4);
                order.writeUInt32BE(target.peer.channel.nextOrder(), 0);
                parts.push(order);
            }
            parts.push(Buffer.from([MessageType.MATCH]));
            const match = Buffer.allocUnsafe(23);
            match.writeUInt8(authority.phase, 0);
            match.writeUInt8(authority.serverSlot, 1);
            match.writeUInt16BE(authority.scores[0], 2);
            match.writeUInt16BE(authority.scores[1], 4);
            match.writeUInt8(authority.games[0], 6);
            match.writeUInt8(authority.games[1], 7);
            match.writeUInt32BE(authority.rallyId >>> 0, 8);
            match.writeUInt8(authority.reason, 12);
            match.writeUInt8(Math.min(Math.max(authority.gamesToWin, 1), 4), 13);
            match.writeBigUInt64BE(BigInt(now), 14);
            match.writeUInt8(mask, 22);
            parts.push(match);
            const data = Buffer.concat(parts);
            if (reliable) {
                target.peer.channel.track(seq, data, now);
            }
            this.#send(target.peer, data);
        }
        authority.dirty = false;
        room.lastMatchUs = now;
    }

    #onDatagram(data: Buffer, remote: RemoteInfo): void {
        const header = parseHeader(data);
        if (!header) {
            return;
        }
        const connection = this.#connection(remote);
        if (!connection) {
            return;
        }
        const now = nowUs();
        this.#requestSchedule();
        if (this.#handleControl(connection, data, header, now)) {
            return;
        }
        this.#handleSession(connection, data, header, now);
    }

    /** Returns true when the packet was a room-lifecycle control request. */
    #handleControl(connection: Connection, data: Buffer, header: Header, now: number): boolean {
        if (header.type === PacketType.LIST) {
            connection.lastUs = now;
            if (connection.room === 0) {
                this.#sendRoomList(connection);
            }
            return true;
        }
        if (
            header.type !== PacketType.CREATE &&
            header.type !== PacketType.JOIN &&
            header.type !== PacketType.RECONNECT
        ) {
            return false;
        }
        connection.lastUs = now;
        if (connection.room !== 0) {
            // Idempotent control requests: retransmit ROOM without reallocating a
            // room or resetting stream orders.
            const room = this.#rooms.get(connection.room);
            if (room && isSlot(connection.slot)) {
                const slot = connection.slot;
                const peer = room.peers[otherSlot(slot)].peer;
                this.#sendRoom(
                    connection,
                    connection.room,
                    slot,
                    room.peers[slot].token,
                    peer !== null,
                );
            }
            return true;
        }
        if (header.type === PacketType.CREATE) {
            this.#createRoom(connection, data, CREATE_HEADER_SIZE, now);
        } else if (header.type === PacketType.JOIN) {
            this.#joinRoom(connection, data, header, now);
        } else {
            this.#reconnectRoom(connection, data, header, now);
        }
        return true;
    }

    #handleSession(connection: Connection, data: Buffer, header: Header, now: number): void {
        const room = this.#rooms.get(connection.room);
        if (!(room && isSlot(connection.slot))) {
            return;
        }
        const slot = connection.slot;
        if (header.room !== connection.room || header.slot !== slot) {
            return;
        }
        if (room.peers[slot].peer !== connection) {
            return;
        }
        connection.lastUs = now;
        room.peers[slot].lastUs = now;
        if (header.type === PacketType.DATA) {
            this.#handleData(connection, data, header);
        } else if (header.type === PacketType.PING) {
            if (data.length === HEADER_SIZE + 8) {
                this.#sendPong(connection, data);
            }
        } else if (header.type === PacketType.LEAVE) {
            this.#leaveRoom(connection, now);
        }
    }

    #createRoom(connection: Connection, data: Buffer, headerSize: number, now: number): void {
        if (this.#rooms.size >= MAX_ROOMS) {
            this.#sendError(connection, 0, ErrorReason.ROOM_FULL);
            return;
        }
        // CREATE is allocation-only: the header room is intentionally ignored
        // so clients can never choose or reserve a room code themselves.
        let code = 0;
        for (let attempt = 0; attempt < 32 && code === 0; attempt += 1) {
            const candidate = 1000 + crypto.randomInt(9000);
            if (!this.#rooms.has(candidate)) {
                code = candidate;
            }
        }
        if (code === 0 || this.#rooms.has(code)) {
            this.#sendError(connection, 0, ErrorReason.ROOM_FULL);
            return;
        }
        const token = crypto.randomBytes(16).toString('hex');
        this.#rooms.set(code, {
            authority: new MatchAuthority(),
            peers: [newPeer(token), newPeer('')],
            createdUs: now,
            password: readPassword(data, headerSize),
            lastMatchUs: 0,
        });
        this.#assign(connection, code, 0, now);
        this.#sendRoom(connection, code, 0, token, false);
    }

    #joinRoom(connection: Connection, data: Buffer, header: Header, now: number): void {
        const code = header.room;
        const room = this.#rooms.get(code);
        if (!(room && room.peers[0].peer)) {
            // A room without a connected host cannot be joined: the new guest
            // would wait forever for a match that can never start. Reconnects
            // use RECONNECT/token and are unaffected.
            this.#sendError(connection, code, ErrorReason.ROOM_NOT_FOUND);
            return;
        }
        // Occupancy and finished-room checks precede the password comparison so
        // a wrong password cannot probe restricted rooms.
        if (room.authority.phase === Phase.GAME_OVER) {
            // One match per room: the host must create a fresh room for a rematch.
            this.#sendError(connection, code, ErrorReason.MATCH_OVER);
            return;
        }
        if (room.peers[1].token !== '') {
            this.#sendError(connection, code, ErrorReason.ROOM_FULL);
            return;
        }
        if (room.password !== readPassword(data, HEADER_SIZE)) {
            this.#sendError(connection, code, ErrorReason.WRONG_PASSWORD);
            return;
        }
        const token = crypto.randomBytes(16).toString('hex');
        room.peers[1] = newPeer(token);
        // A fresh opponent must not inherit a host READY from an earlier guest.
        room.authority.ready = [false, false];
        this.#assign(connection, code, 1, now);
        room.authority.onReconnect(1);
        this.#sendRoom(connection, code, 1, token, true);
        this.#notifyPeer(code, 0, PacketType.PEER_JOINED, 1, 0);
    }

    #reconnectRoom(connection: Connection, data: Buffer, header: Header, now: number): void {
        const code = header.room;
        const room = this.#rooms.get(code);
        if (!room) {
            this.#sendError(connection, code, ErrorReason.RECONNECT_EXPIRED);
            return;
        }
        const token = readString8(data, HEADER_SIZE);
        if (token === '') {
            this.#sendError(connection, code, ErrorReason.RECONNECT_EXPIRED);
            return;
        }
        const slot = room.peers[0].token === token ? 0 : room.peers[1].token === token ? 1 : -1;
        if (!isSlot(slot)) {
            this.#sendError(connection, code, ErrorReason.RECONNECT_EXPIRED);
            return;
        }
        const previous = room.peers[slot];
        if (
            !previous.connected &&
            previous.disconnectedUs > 0 &&
            now - previous.disconnectedUs >= RECONNECT_GRACE_US
        ) {
            this.#sendError(connection, code, ErrorReason.RECONNECT_EXPIRED);
            return;
        }
        const authority = room.authority;
        authority.onDisconnect(slot);
        room.peers[slot].peer = null;
        room.peers[slot].connected = false;
        this.#assign(connection, code, slot, now);
        this.#sendRoom(connection, code, slot, token, room.peers[otherSlot(slot)].peer !== null);
        const other = otherSlot(slot);
        if (room.peers[other].peer) {
            this.#notifyPeer(code, other, PacketType.PEER_JOINED, slot, 0);
        }
        authority.onReconnect(slot);
        this.#broadcastMatch(code, now);
    }

    #handleData(connection: Connection, data: Buffer, header: Header): void {
        const reliable = (header.flags & Flag.RELIABLE) !== 0;
        const offset = payloadOffset(reliable);
        if (data.length <= offset) {
            return;
        }
        const message = data.readUInt8(offset);
        // MATCH is server-only and can never enter the forwarding path.
        if (
            message === MessageType.MATCH ||
            !validMessage(message, reliable, data.length - offset - 1)
        ) {
            return;
        }
        if (reliable) {
            connection.channel.receive(data, header.seq, data.readUInt32BE(HEADER_SIZE));
            return;
        }
        if (
            message === MessageType.PADDLE ||
            message === MessageType.BALL ||
            message === MessageType.VOICE
        ) {
            const previous = connection.snapshots.get(message);
            if (previous !== undefined && !newer(header.seq, previous)) {
                return;
            }
            connection.snapshots.set(message, header.seq);
        }
        this.#dispatchData(connection, data, false);
    }

    #deliverReliable(connection: Connection, data: Buffer): void {
        const header = parseHeader(data);
        if (!(header && isSlot(connection.slot))) {
            return;
        }
        const room = this.#rooms.get(connection.room);
        if (!room || room.peers[connection.slot].peer !== connection) {
            return;
        }
        this.#dispatchData(connection, data, true);
    }

    #dispatchData(connection: Connection, data: Buffer, reliable: boolean): void {
        const room = this.#rooms.get(connection.room);
        if (!(room && isSlot(connection.slot))) {
            return;
        }
        const slot = connection.slot;
        const authority = room.authority;
        const message = data.readUInt8(payloadOffset(reliable));
        let cursor = payloadOffset(reliable) + 1;
        if (message === MessageType.ACK) {
            if (data.length < cursor + 4) {
                return;
            }
            connection.channel.acknowledge(data.readUInt32BE(cursor));
            return;
        }
        if (isGameplay(message)) {
            if (data.length < cursor + 4) {
                return;
            }
            if (data.readUInt32BE(cursor) !== authority.rallyId >>> 0) {
                return;
            }
            cursor += 4;
        }
        const accepted = this.#applyMessage(authority, slot, message, data, cursor);
        if (accepted === null) {
            return;
        }
        if (authority.dirty) {
            this.#broadcastMatch(connection.room, nowUs());
        }
        if (!accepted) {
            return;
        }
        const target = room.peers[otherSlot(slot)].peer;
        if (target) {
            this.#forwardData(target, data, slot, reliable);
        }
    }

    /**
     * Applies one ordered message to the authority. `null` means the payload was
     * truncated and must be dropped without touching match state.
     */
    #applyMessage(
        authority: MatchAuthority,
        slot: Slot,
        message: number,
        data: Buffer,
        cursor: number,
    ): boolean | null {
        switch (message) {
            case MessageType.READY:
                if (data.length < cursor + 1) {
                    return null;
                }
                authority.setReady(slot, data.readUInt8(cursor));
                return true;
            case MessageType.HIT:
                if (data.length < cursor + 72) {
                    return null;
                }
                return authority.onHit(slot, readHit(data, cursor));
            case MessageType.PADDLE:
                if (data.length < cursor + 53) {
                    return null;
                }
                return validPaddle(data, cursor);
            case MessageType.EVENT:
                if (data.length < cursor + 30) {
                    return null;
                }
                return authority.onEvent(slot, readEvent(data, cursor));
            case MessageType.BALL:
                if (data.length < cursor + 49 || !validBall(data, cursor)) {
                    return null;
                }
                // The server also streams the held/tossed ball position while
                // WAITING_SERVE so the receiver can place its presentation ball
                // on the real palm anchor. These pre-rally snapshots use
                // stroke_id 0 and only the serving slot may emit them.
                if (authority.phase === Phase.WAITING_SERVE) {
                    return (
                        slot === authority.serverSlot &&
                        data.readUInt32BE(cursor) === 0 &&
                        data.readUInt8(cursor + 4) === authority.serverSlot
                    );
                }
                return (
                    authority.phase === Phase.RALLY &&
                    slot === authority.ballOwnerSlot &&
                    data.readUInt32BE(cursor) === authority.lastStrokeId >>> 0 &&
                    data.readUInt8(cursor + 4) === authority.lastHitterSlot
                );
            case MessageType.HIT_ACK:
                if (data.length < cursor + 4) {
                    return null;
                }
                return (
                    authority.phase === Phase.RALLY &&
                    slot === authority.ballOwnerSlot &&
                    data.readUInt32BE(cursor) === authority.lastStrokeId >>> 0
                );
            default:
                return true;
        }
    }

    #forwardData(target: Connection, packet: Buffer, sender: Slot, reliable: boolean): void {
        // Reuse the packet and stamp the authenticated slot + server sequence.
        // Reliable downlink order is independent of the uplink stream.
        const out = Buffer.from(packet);
        out.writeUInt8(sender, 5);
        const seq = this.#nextSeq();
        out.writeUInt32BE(seq, 8);
        out.writeUInt32BE(0, 13);
        if (reliable) {
            out.writeUInt32BE(target.channel.nextOrder(), HEADER_SIZE);
            target.channel.track(seq, out, nowUs());
        }
        this.#send(target, out);
    }

    #leaveRoom(connection: Connection, now: number): void {
        const code = connection.room;
        if (code === 0 || !isSlot(connection.slot)) {
            return;
        }
        const room = this.#rooms.get(code);
        if (!room) {
            return;
        }
        const slot = connection.slot;
        room.peers[slot].token = '';
        room.peers[slot].peer = null;
        room.peers[slot].connected = false;
        room.authority.onDisconnect(slot);
        connection.room = 0;
        connection.slot = -1;
        const other = otherSlot(slot);
        if (room.peers[other].peer) {
            this.#notifyPeer(code, other, PacketType.PEER_LEFT, slot, 0);
        }
        // An explicit LEAVE is final even while the opponent is temporarily
        // offline; otherwise a later reconnect would enter a PAUSED room whose
        // opponent can never return (the leaver's token was just cleared).
        room.authority.forfeit(slot);
        if (room.authority.dirty) {
            this.#broadcastMatch(code, now);
        }
        if (!room.peers[other].peer) {
            if (room.peers[0].token === '' && room.peers[1].token === '') {
                this.#rooms.delete(code);
            } else if (room.authority.phase === Phase.GAME_OVER && room.peers[other].token === '') {
                // No connected player and no reserved token can return: the
                // result can never be delivered, so drop the room immediately.
                // A disconnected opponent keeps its token/grace window and
                // must still be able to reconnect to see the final result.
                room.peers[0].token = '';
                room.peers[1].token = '';
                this.#rooms.delete(code);
            }
        }
    }

    #assign(connection: Connection, code: number, slot: Slot, now: number): void {
        connection.room = code;
        connection.slot = slot;
        connection.lastUs = now;
        const room = this.#rooms.get(code);
        if (!room) {
            return;
        }
        // A connection can be rebound to a room after LEAVE->CREATE on the same
        // source port. The client starts a new reliable stream, so the relay
        // must reset its half as well instead of waiting for old order numbers.
        connection.channel.reset();
        connection.snapshots.clear();
        room.peers[slot].peer = connection;
        room.peers[slot].connected = true;
        room.peers[slot].lastUs = now;
        room.peers[slot].disconnectedUs = 0;
    }

    #markDisconnected(code: number, slot: Slot, now: number): void {
        const room = this.#rooms.get(code);
        if (!room?.peers[slot].peer) {
            return;
        }
        room.peers[slot].peer = null;
        room.peers[slot].connected = false;
        room.peers[slot].disconnectedUs = now;
        const other = otherSlot(slot);
        if (room.peers[other].peer) {
            this.#notifyPeer(
                code,
                other,
                PacketType.PEER_LEFT,
                slot,
                Math.round(RECONNECT_GRACE_US / 1000),
            );
        }
        room.authority.onDisconnect(slot);
        this.#broadcastMatch(code, now);
    }

    #expireSlot(code: number, slot: Slot, now: number): void {
        const room = this.#rooms.get(code);
        if (!room) {
            return;
        }
        room.peers[slot].token = '';
        room.peers[slot].peer = null;
        room.peers[slot].connected = false;
        room.authority.onDisconnect(slot);
        const other = otherSlot(slot);
        if (room.peers[other].peer) {
            this.#notifyPeer(code, other, PacketType.PEER_LEFT, slot, 0);
        }
        // Same rule as an explicit LEAVE: the expired slot cannot return, so
        // the remaining player must not be left in a PAUSED room.
        room.authority.forfeit(slot);
        if (room.authority.dirty) {
            this.#broadcastMatch(code, now);
        }
    }

    #dropConnection(key: string, now: number): void {
        const connection = this.#connections.get(key);
        if (!connection) {
            return;
        }
        this.#connections.delete(key);
        if (connection.room !== 0 && isSlot(connection.slot)) {
            const room = this.#rooms.get(connection.room);
            if (room && room.peers[connection.slot].peer === connection) {
                this.#markDisconnected(connection.room, connection.slot, now);
            }
        }
        connection.room = 0;
        connection.slot = -1;
    }

    // ---- next-deadline scheduler ------------------------------------------
    // Nothing runs on a fixed polling interval: every timer-driven concern
    // (retransmit, peer liveness, phase timers, snapshot cadence, grace expiry)
    // publishes its own absolute deadline, and the relay sleeps until the
    // earliest one. A relay with no rooms and no connections schedules nothing
    // at all, so an idle server does zero work.

    #armableDeadline(now: number): number {
        let earliest = Number.POSITIVE_INFINITY;
        for (const connection of this.#connections.values()) {
            const retry = connection.channel.nextRetryUs();
            if (retry < earliest) {
                earliest = retry;
            }
            const liveness = connection.lastUs + PEER_TIMEOUT_US;
            if (liveness < earliest) {
                earliest = liveness;
            }
        }
        for (const room of this.#rooms.values()) {
            const phase = room.authority.nextDeadlineUs(now);
            if (phase < earliest) {
                earliest = phase;
            }
            if (room.peers[0].peer || room.peers[1].peer) {
                const snapshot = room.lastMatchUs + MATCH_SEND_INTERVAL_US;
                if (snapshot < earliest) {
                    earliest = snapshot;
                }
            }
        }
        if (this.#rooms.size > 0 && this.#nextCleanupUs < earliest) {
            earliest = this.#nextCleanupUs;
        }
        return earliest;
    }

    // A packet can create a connection, a room or a reliable retry, all of which
    // publish earlier deadlines. Requests are coalesced into one rescan per
    // event-loop turn so a burst of packets never rescans per datagram.
    #requestSchedule(): void {
        if (this.#rescanQueued) {
            return;
        }
        this.#rescanQueued = true;
        setImmediate(() => {
            this.#rescanQueued = false;
            this.#schedule();
        });
    }

    #schedule(): void {
        if (this.#timer) {
            clearTimeout(this.#timer);
            this.#timer = null;
        }
        const now = nowUs();
        const deadline = this.#armableDeadline(now);
        if (deadline === Number.POSITIVE_INFINITY) {
            return; // Fully idle: no wakeup is scheduled.
        }
        // setTimeout() is millisecond-granular; round up so a deadline is never
        // observed early enough to be treated as "not due yet".
        const delayMs = Math.max(0, Math.ceil((deadline - now) / 1000));
        this.#timer = setTimeout(() => {
            this.#timer = null;
            this.#wakeups += 1;
            this.#runDue();
            this.#schedule();
        }, delayMs);
        this.#timer.unref();
    }

    #runDue(): void {
        const now = nowUs();
        for (const [key, connection] of [...this.#connections]) {
            connection.channel.poll(now);
            if (connection.channel.failed || now - connection.lastUs > PEER_TIMEOUT_US) {
                this.#dropConnection(key, now);
            }
        }
        // Every authority advances by the same elapsed wall time; they were all
        // waiting on the same clock.
        const delta = Math.max(0, (now - this.#lastPhaseUs) / 1_000_000);
        this.#lastPhaseUs = now;
        for (const [code, room] of [...this.#rooms]) {
            room.authority.update(delta);
            if (
                room.authority.dirty ||
                ((room.peers[0].peer || room.peers[1].peer) &&
                    now - room.lastMatchUs >= MATCH_SEND_INTERVAL_US)
            ) {
                this.#broadcastMatch(code, now);
            }
        }
        if (now >= this.#nextCleanupUs) {
            this.#nextCleanupUs = now + CLEANUP_INTERVAL_US;
            this.#cleanup(now);
        }
    }

    #cleanup(now: number): void {
        for (const [code, room] of [...this.#rooms]) {
            for (const slot of [0, 1] as const) {
                const peer = room.peers[slot];
                if (peer.peer) {
                    if (now - peer.lastUs > PEER_TIMEOUT_US) {
                        this.#dropConnection(peer.peer.key, now);
                    }
                } else if (peer.token !== '' && peer.disconnectedUs > 0) {
                    if (now - peer.disconnectedUs > RECONNECT_GRACE_US) {
                        this.#expireSlot(code, slot, now);
                    }
                }
            }
            const current = this.#rooms.get(code);
            if (current && current.peers[0].token === '' && current.peers[1].token === '') {
                this.#rooms.delete(code);
            }
        }
    }
}
