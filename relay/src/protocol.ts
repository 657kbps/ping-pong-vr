import { BALL_MAX_SPEED, BALL_MAX_SPIN, ROOM_HALF_X, ROOM_HALF_Z } from './constants.js';

/**
 * PPV3 wire format: big-endian, shared with the Godot client through
 * scripts/online/online_protocol.gd. CREATE has no room field because the
 * relay allocates it; all other packets use the room-bearing 17-byte header.
 * Every length is validated before a payload is decoded so a truncated packet
 * can never fabricate state.
 */

export const MAGIC = 0x50_50_56_33; // "PPV3"
export const HEADER_SIZE = 17;
export const CREATE_HEADER_SIZE = 15;
export const MAX_PACKET_SIZE = 1200;
/** u16 room code, u8 flags (bit 0 = password), u8 connected players. */
export const ROOM_LIST_ENTRY_BYTES = 4;
/** Keeps one ROOM_LIST response comfortably below MAX_PACKET_SIZE. */
export const MAX_ROOM_LIST_ENTRIES = 200;
/** UTF-8 byte cap for room passwords; empty string means no password. */
export const MAX_PASSWORD_BYTES = 64;
/** IMA ADPCM 16 kHz mono, 20 ms frames: 3-byte state + 160 nibble bytes. */
export const VOICE_ADPCM_BYTES = 163;
/** Version byte + current frame + previous frame (FEC for one lost packet). */
export const VOICE_PAYLOAD_BYTES = 1 + VOICE_ADPCM_BYTES * 2;
/** Pre-compression PCM16 size, still accepted during a rolling update. */
export const VOICE_LEGACY_BYTES = 640;
export const SERVER_SLOT = 2;
export const RELIABLE_ORDER_SIZE = 4;

export const Flag = {
    RELIABLE: 1,
    SNAPSHOT: 2,
} as const;

export const PacketType = {
    CREATE: 1,
    JOIN: 2,
    ROOM: 3,
    PEER_JOINED: 4,
    PEER_LEFT: 5,
    DATA: 6,
    PING: 7,
    PONG: 8,
    LEAVE: 9,
    ERROR: 10,
    RECONNECT: 11,
    /** Lobby request: list joinable rooms. */
    LIST: 12,
    /** Lobby response: u16 count followed by count * 4-byte room entries. */
    ROOM_LIST: 13,
} as const;

export const MessageType = {
    ACK: 1,
    PADDLE: 20,
    HIT: 21,
    BALL: 22,
    EVENT: 23,
    MATCH: 24,
    READY: 26,
    VOICE: 29,
    HIT_ACK: 30,
    PEER_PING: 31,
    PEER_PONG: 32,
} as const;

export const BallEvent = {
    TABLE_BOUNCE: 1,
    TABLE_EDGE: 2,
    NET: 3,
    FLOOR: 4,
    OUT: 5,
} as const;

export const ErrorReason = {
    ROOM_NOT_FOUND: 1,
    ROOM_FULL: 2,
    RECONNECT_EXPIRED: 4,
    CONNECT_TIMEOUT: 5,
    MATCH_OVER: 6,
    WRONG_PASSWORD: 7,
} as const;

export interface Header {
    readonly type: number;
    readonly slot: number;
    readonly room: number;
    readonly seq: number;
    readonly flags: number;
    readonly ack: number;
}

export type Vec3 = readonly [number, number, number];

export interface BallHit {
    readonly strokeId: number;
    readonly simTime: number;
    readonly position: Vec3;
    readonly velocity: Vec3;
    readonly spin: Vec3;
    readonly contact: Vec3;
    readonly normal: Vec3;
}

export interface BallEventData {
    readonly kind: number;
    readonly side: number;
    readonly position: Vec3;
    readonly speed: number;
    readonly normal: Vec3;
}

export interface PaddleState {
    readonly position: Vec3;
    readonly rotation: readonly [number, number, number, number];
    readonly linear: Vec3;
    readonly angular: Vec3;
    readonly valid: boolean;
}

export function writeHeader(
    type: number,
    slot: number,
    room: number,
    seq: number,
    flags = 0,
    ack = 0,
): Buffer {
    if (type === PacketType.CREATE) {
        // CREATE intentionally has no room bytes: room allocation happens on
        // the relay, and the first CREATE cannot name a room it does not own.
        const create = Buffer.allocUnsafe(CREATE_HEADER_SIZE);
        create.writeUInt32BE(MAGIC, 0);
        create.writeUInt8(type, 4);
        create.writeUInt8(slot & 0xff, 5);
        create.writeUInt32BE(seq >>> 0, 6);
        create.writeUInt8(flags, 10);
        create.writeUInt32BE(ack >>> 0, 11);
        return create;
    }
    const packet = Buffer.allocUnsafe(HEADER_SIZE);
    packet.writeUInt32BE(MAGIC, 0);
    packet.writeUInt8(type, 4);
    packet.writeUInt8(slot & 0xff, 5);
    packet.writeUInt16BE(room & 0xffff, 6);
    packet.writeUInt32BE(seq >>> 0, 8);
    packet.writeUInt8(flags, 12);
    packet.writeUInt32BE(ack >>> 0, 13);
    return packet;
}

export function parseHeader(data: Buffer): Header | null {
    if (data.length < CREATE_HEADER_SIZE || data.length > MAX_PACKET_SIZE) {
        return null;
    }
    if (data.readUInt32BE(0) !== MAGIC) {
        return null;
    }
    const type = data.readUInt8(4);
    const slot = data.readUInt8(5);
    if (type === PacketType.CREATE) {
        return {
            type,
            slot,
            room: 0,
            seq: data.readUInt32BE(6),
            flags: data.readUInt8(10),
            ack: data.readUInt32BE(11),
        };
    }
    if (data.length < HEADER_SIZE) {
        return null;
    }
    return {
        type,
        slot,
        room: data.readUInt16BE(6),
        seq: data.readUInt32BE(8),
        flags: data.readUInt8(12),
        ack: data.readUInt32BE(13),
    };
}

export function payloadOffset(reliable: boolean): number {
    return HEADER_SIZE + (reliable ? RELIABLE_ORDER_SIZE : 0);
}

export function isGameplay(message: number): boolean {
    return (
        message === MessageType.HIT ||
        message === MessageType.BALL ||
        message === MessageType.EVENT ||
        message === MessageType.HIT_ACK
    );
}

/** Exact wire-length validation; mirrors OnlineProtocol.valid_message(). */
export function validMessage(message: number, reliable: boolean, size: number): boolean {
    switch (message) {
        case MessageType.ACK:
            return !reliable && size === 4;
        case MessageType.PADDLE:
            return !reliable && size === 53;
        case MessageType.HIT:
            return reliable && size === 4 + 72;
        case MessageType.BALL:
            return !reliable && size === 4 + 4 + 1 + 44;
        case MessageType.EVENT:
            return reliable && size === 4 + 30;
        case MessageType.MATCH:
            return size === 23;
        case MessageType.READY:
            return reliable && size === 1;
        case MessageType.HIT_ACK:
            return reliable && size === 8;
        case MessageType.PEER_PING:
        case MessageType.PEER_PONG:
            return !reliable && size === 8;
        case MessageType.VOICE:
            return (
                !reliable && (size === 4 + VOICE_PAYLOAD_BYTES || size === 4 + VOICE_LEGACY_BYTES)
            );
        default:
            return false;
    }
}

function readVec3(data: Buffer, offset: number): Vec3 {
    return [data.readFloatBE(offset), data.readFloatBE(offset + 4), data.readFloatBE(offset + 8)];
}

export function readHit(data: Buffer, offset: number): BallHit {
    return {
        strokeId: data.readUInt32BE(offset),
        simTime: Number(data.readBigUInt64BE(offset + 4)),
        position: readVec3(data, offset + 12),
        velocity: readVec3(data, offset + 24),
        spin: readVec3(data, offset + 36),
        contact: readVec3(data, offset + 48),
        normal: readVec3(data, offset + 60),
    };
}

export function readEvent(data: Buffer, offset: number): BallEventData {
    const rawSide = data.readUInt8(offset + 1);
    return {
        kind: data.readUInt8(offset),
        side: rawSide > 127 ? rawSide - 256 : rawSide,
        position: readVec3(data, offset + 2),
        speed: data.readFloatBE(offset + 14),
        normal: readVec3(data, offset + 18),
    };
}

export function readPaddle(data: Buffer, offset: number): PaddleState {
    const rotation: [number, number, number, number] = [
        data.readFloatBE(offset + 12),
        data.readFloatBE(offset + 16),
        data.readFloatBE(offset + 20),
        data.readFloatBE(offset + 24),
    ];
    return {
        position: readVec3(data, offset),
        rotation,
        linear: readVec3(data, offset + 28),
        angular: readVec3(data, offset + 40),
        valid: data.readUInt8(offset + 52) !== 0,
    };
}

/** Validate the 49-byte BALL block (stroke, hitter, sim time, 3 vectors). */
export function validBall(data: Buffer, offset: number): boolean {
    const readVec3 = (at: number): Vec3 => [
        data.readFloatBE(at),
        data.readFloatBE(at + 4),
        data.readFloatBE(at + 8),
    ];
    // The cursor points at stroke_id: hitter +4, sim_time +5..+12.
    const position = readVec3(offset + 13);
    const velocity = readVec3(offset + 25);
    const spin = readVec3(offset + 37);
    if (
        !(
            position.every(Number.isFinite) &&
            velocity.every(Number.isFinite) &&
            spin.every(Number.isFinite)
        )
    ) {
        return false;
    }
    if (Math.hypot(...velocity) > BALL_MAX_SPEED + 0.5) {
        return false;
    }
    if (Math.hypot(...spin) > BALL_MAX_SPIN + 1.0) {
        return false;
    }
    return (
        Math.abs(position[0]) <= ROOM_HALF_X + 4.0 &&
        Math.abs(position[2]) <= ROOM_HALF_Z + 4.0 &&
        position[1] >= -3.0 &&
        position[1] <= 6.0
    );
}

/** Reject NaN/Infinity and non-unit quaternions before forwarding a paddle pose. */
export function validPaddle(data: Buffer, offset: number): boolean {
    const paddle = readPaddle(data, offset);
    if (
        !(
            paddle.position.every(Number.isFinite) &&
            paddle.rotation.every(Number.isFinite) &&
            paddle.linear.every(Number.isFinite) &&
            paddle.angular.every(Number.isFinite)
        )
    ) {
        return false;
    }
    const lengthSquared = paddle.rotation.reduce((sum, value) => sum + value * value, 0);
    return Math.abs(lengthSquared - 1) <= 0.02;
}

export function readString8(data: Buffer, offset: number): string {
    if (data.length <= offset) {
        return '';
    }
    const length = data.readUInt8(offset);
    if (length === 0 || data.length < offset + 1 + length) {
        return '';
    }
    return data.subarray(offset + 1, offset + 1 + length).toString('utf8');
}

export function writeString8(value: string): Buffer {
    const bytes = Buffer.from(value, 'utf8').subarray(0, 255);
    return Buffer.concat([Buffer.from([bytes.length]), bytes]);
}
