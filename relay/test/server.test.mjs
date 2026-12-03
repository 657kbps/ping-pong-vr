// Server-side unit tests: reliable stream semantics, MATCH authority rules and
// wire validation. These used to live in the Godot fault suite and drove an
// in-engine copy of the relay; they now run against the shipped server code.

import assert from 'node:assert/strict';
import dgram from 'node:dgram';
import test from 'node:test';
import { MatchAuthority, otherSlot, Phase, Reason } from '../dist/match.js';
import {
    BallEvent,
    MessageType,
    parseHeader,
    VOICE_LEGACY_BYTES,
    VOICE_PAYLOAD_BYTES,
    validBall,
    validMessage,
    validPaddle,
    writeHeader,
    writeString8,
} from '../dist/protocol.js';
import { advance, newer, ReliableChannel, WINDOW } from '../dist/reliable.js';

function channel() {
    const delivered = [];
    const resends = [];
    const acks = [];
    const instance = new ReliableChannel({
        deliver: (data) => delivered.push(data),
        ackRequired: (seq) => acks.push(seq),
        retransmit: (data) => resends.push(data),
    });
    return { instance, delivered, resends, acks };
}

function hit(strokeId, overrides = {}) {
    return {
        strokeId,
        simTime: 0,
        position: [0, 1, 0],
        velocity: [5, 0, 0],
        spin: [0, 0, 0],
        contact: [0, 1, 0],
        normal: [1, 0, 0],
        ...overrides,
    };
}

function paddlePacket(rotation = [0, 0, 0, 1], options = {}) {
    const buffer = Buffer.alloc(53);
    const position = options.position ?? [0, 1, 0];
    const linear = options.linear ?? [0, 0, 0];
    const angular = options.angular ?? [0, 0, 0];
    position.forEach((value, index) => {
        buffer.writeFloatBE(value, index * 4);
    });
    rotation.forEach((value, index) => {
        buffer.writeFloatBE(value, 12 + index * 4);
    });
    linear.forEach((value, index) => {
        buffer.writeFloatBE(value, 28 + index * 4);
    });
    angular.forEach((value, index) => {
        buffer.writeFloatBE(value, 40 + index * 4);
    });
    buffer.writeUInt8(options.valid === false ? 0 : 1, 52);
    return buffer;
}

test('reliable stream waits for the missing hole', () => {
    const { instance, delivered } = channel();
    instance.receive(Buffer.from([2]), 200, 2);
    assert.equal(delivered.length, 0);
    instance.receive(Buffer.from([1]), 100, 1);
    assert.deepEqual(
        delivered.map((b) => b[0]),
        [1, 2],
    );
    instance.receive(Buffer.from([1]), 100, 1);
    assert.deepEqual(
        delivered.map((b) => b[0]),
        [1, 2],
        'duplicate is only ACKed',
    );
});

test('reliable stream survives u32 wrap and survives window exhaustion failure', () => {
    assert.ok(newer(1, 0xffffffff));
    assert.ok(!newer(0xffffffff, 1));
    assert.equal(advance(0xffffffff), 1);

    const { instance } = channel();
    for (let index = 0; index < WINDOW; index += 1) {
        instance.track(index, Buffer.alloc(1), 0);
    }
    instance.track(WINDOW, Buffer.alloc(1), 0);
    assert.ok(instance.failed);
});

test('reliable stream retransmits, then fails instead of skipping a gap', () => {
    const { instance, resends } = channel();
    instance.track(7, Buffer.from([9]), 0);
    instance.poll(200_000);
    assert.equal(resends.length, 1);
    instance.poll(9_000_000);
    assert.ok(instance.failed);
});

test('wire validation rejects truncated and server-only payloads', () => {
    assert.ok(validMessage(MessageType.HIT, true, 4 + 72));
    assert.ok(!validMessage(MessageType.HIT, true, 4 + 71));
    assert.ok(validMessage(MessageType.MATCH, false, 23));
    assert.ok(!validMessage(MessageType.MATCH, false, 22));
    assert.ok(validMessage(MessageType.READY, true, 1));
    assert.ok(!validMessage(MessageType.READY, false, 1));
    assert.ok(validMessage(MessageType.VOICE, false, 4 + VOICE_PAYLOAD_BYTES));
    assert.ok(
        validMessage(MessageType.VOICE, false, 4 + VOICE_LEGACY_BYTES),
        'raw PCM peers remain readable during a rolling update',
    );
    assert.ok(!validMessage(MessageType.VOICE, false, 4 + VOICE_PAYLOAD_BYTES - 1));
    assert.ok(!validMessage(MessageType.VOICE, true, 4 + VOICE_PAYLOAD_BYTES));

    const header = parseHeader(writeHeader(6, 2, 1234, 99, 1, 0));
    assert.deepEqual(header, { type: 6, slot: 2, room: 1234, seq: 99, flags: 1, ack: 0 });
    assert.equal(parseHeader(Buffer.alloc(4)), null);
});

test('ball validation reads position/velocity/spin at the documented offsets', () => {
    const body = Buffer.alloc(49);
    body.writeUInt32BE(1, 0); // stroke_id
    body.writeUInt8(0, 4); // hitter
    // Deliberately pick sim_time bytes that decode as NaN floats. A validator
    // reading from the wrong offset would reject this otherwise legal state.
    body.writeBigUInt64BE(0x7fc0_0000_7fc0_0000n, 5);
    for (const [offset, values] of [
        [13, [1, 1.2, 0.1]],
        [25, [2, -1, 0.5]],
        [37, [10, 0, -5]],
    ]) {
        body.writeFloatBE(values[0], offset);
        body.writeFloatBE(values[1], offset + 4);
        body.writeFloatBE(values[2], offset + 8);
    }
    assert.ok(validBall(body, 0), 'legal BALL state is accepted');

    body.writeFloatBE(99, 13);
    assert.ok(!validBall(body, 0), 'out-of-room position is rejected');
    body.writeFloatBE(1, 13);
    body.writeFloatBE(Number.NaN, 25);
    assert.ok(!validBall(body, 0), 'non-finite velocity is rejected');
    body.writeFloatBE(0, 25);
    body.writeFloatBE(1e6, 37);
    assert.ok(!validBall(body, 0), 'implausible spin is rejected');
});

test('paddle validation rejects non-finite vectors and non-unit quaternions', () => {
    assert.ok(validPaddle(paddlePacket(), 0));
    assert.ok(!validPaddle(paddlePacket([0, 0, 0, 0]), 0), 'zero quaternion is invalid');
    assert.ok(!validPaddle(paddlePacket([0, 0, 0, 2]), 0), 'scaled quaternion is invalid');
    assert.ok(!validPaddle(paddlePacket([0, 0, 0, Number.NaN]), 0), 'NaN quaternion is invalid');
    assert.ok(
        !validPaddle(paddlePacket([0, 0, 0, 1], { linear: [Number.POSITIVE_INFINITY, 0, 0] }), 0),
    );
});

// Events are reported by whoever owns the ball; `side` is expressed in that
// slot's local frame and canonicalised by the authority (slot 1 flips it).
function report(authority, slot, kind, side) {
    return authority.onEvent(slot, {
        kind,
        side,
        position: [0, 0.2, 0],
        speed: 1,
        normal: [0, 1, 0],
    });
}

function started() {
    const authority = new MatchAuthority();
    authority.setReady(0, 1);
    authority.setReady(1, 1);
    authority.update(1.0);
    authority.onHit(0, hit(1));
    return authority;
}

test('rally timeout replays an endless rally without awarding a point', () => {
    const authority = started();
    const before = authority.rallyId;
    authority.update(25.1);
    assert.equal(authority.phase, Phase.POINT);
    assert.equal(authority.reason, Reason.RALLY_TIMEOUT);
    assert.deepEqual(authority.scores, [0, 0]);
    authority.update(1.6);
    assert.equal(authority.phase, Phase.WAITING_SERVE);
    assert.ok(authority.rallyId > before, 'a fresh serve follows the rally reset');
});

test('serve net touch only becomes a let after a legal receiver bounce', () => {
    const authority = started();
    assert.equal(authority.phase, Phase.RALLY);
    report(authority, 1, BallEvent.TABLE_BOUNCE, 1);
    report(authority, 1, BallEvent.NET, 1);
    assert.equal(authority.phase, Phase.RALLY, 'net contact alone must not end the rally');
    report(authority, 1, BallEvent.TABLE_BOUNCE, -1);
    assert.equal(authority.phase, Phase.POINT);
    assert.equal(authority.reason, Reason.LET_NET);
    assert.deepEqual(authority.scores, [0, 0], 'a let awards no point');
});

test('net serve falling short loses the point', () => {
    const authority = started();
    report(authority, 1, BallEvent.TABLE_BOUNCE, 1);
    report(authority, 1, BallEvent.NET, 1);
    report(authority, 1, BallEvent.FLOOR, -1);
    assert.equal(authority.reason, Reason.BALL_OUT);
    assert.deepEqual(authority.scores, [0, 1]);
});

test('two bounces on the receiver half award the point to the hitter', () => {
    const authority = started();
    report(authority, 1, BallEvent.TABLE_BOUNCE, 1);
    report(authority, 1, BallEvent.TABLE_BOUNCE, -1);
    report(authority, 1, BallEvent.TABLE_BOUNCE, -1);
    assert.equal(authority.reason, Reason.DOUBLE_BOUNCE);
    assert.deepEqual(authority.scores, [1, 0]);
});

test('hitting the ball back onto the own half loses the point', () => {
    const authority = started();
    report(authority, 1, BallEvent.TABLE_BOUNCE, 1);
    report(authority, 1, BallEvent.TABLE_BOUNCE, -1);
    assert.ok(authority.onHit(1, hit(2)));
    // Slot 0 reports side=+1, which is the canonical half of the hitter (slot 1),
    // so the ball landed on the striker's own half and the point goes to slot 0.
    report(authority, 0, BallEvent.TABLE_BOUNCE, 1);
    assert.equal(authority.reason, Reason.OWN_SIDE);
    assert.deepEqual(authority.scores, [1, 0]);
});

test('serve timeout replays the serve without awarding a point', () => {
    const authority = new MatchAuthority();
    authority.setReady(0, 1);
    authority.setReady(1, 1);
    authority.update(1.0);
    const firstRally = authority.rallyId;
    authority.update(8.5);
    assert.equal(authority.phase, Phase.WAITING_SERVE);
    assert.ok(authority.rallyId > firstRally, 'a fresh rally id re-arms the serve');
    assert.deepEqual(authority.scores, [0, 0]);
});

test('forfeit ends the match for the remaining player', () => {
    const authority = new MatchAuthority();
    authority.setReady(0, 3);
    authority.setReady(1, 1);
    authority.update(1.0);
    assert.equal(authority.forfeit(1), true);
    assert.equal(authority.phase, Phase.GAME_OVER);
    assert.equal(authority.reason, Reason.FORFEIT);
    assert.deepEqual(authority.games, [3, 0]);
});

test('both players can start a rematch in the same finished room', () => {
    const authority = started();
    authority.scores = [10, 0];
    authority.awardPoint(0, Reason.BALL_OUT);
    assert.equal(authority.phase, Phase.POINT, 'the winning point pauses first');
    authority.update(2.1);
    assert.equal(authority.phase, Phase.GAME_OVER);
    assert.deepEqual(authority.ready, [false, false], 'result clears stale ready flags');

    authority.setReady(0, 1);
    assert.equal(authority.phase, Phase.GAME_OVER, 'one player cannot force a rematch');
    authority.setReady(1, 1);
    assert.equal(authority.phase, Phase.WELCOME, 'both players ready start a new match');
    authority.update(1.0);
    assert.equal(authority.phase, Phase.WAITING_SERVE);
    assert.deepEqual(authority.scores, [0, 0]);
    assert.deepEqual(authority.games, [0, 0]);
});

test('forfeit after the winning point keeps the original result', () => {
    const authority = started();
    authority.scores = [10, 0];
    authority.awardPoint(0, Reason.BALL_OUT);
    assert.equal(authority.phase, Phase.POINT);
    assert.deepEqual(authority.games, [1, 0], 'the winning point already counted the game');

    assert.equal(
        authority.forfeit(1),
        false,
        'the loser leaving during the pause is not a new result',
    );
    assert.equal(authority.phase, Phase.GAME_OVER);
    assert.deepEqual(authority.games, [1, 0], 'the completed result must not be rewritten');
    assert.deepEqual(authority.scores, [11, 0]);
    assert.equal(authority.reason, Reason.BALL_OUT, 'forfeit must not replace the point reason');
});

test('READY during a rally is ignored and cannot rewrite the match format', () => {
    const authority = new MatchAuthority();
    authority.setReady(0, 3);
    authority.setReady(1, 1);
    authority.update(1.0);
    assert.equal(authority.phase, Phase.WAITING_SERVE);
    assert.equal(authority.gamesToWin, 3, 'host lobby READY selects best-of-five');
    authority.onHit(0, hit(1));
    assert.equal(authority.phase, Phase.RALLY);

    authority.setReady(0, 1);
    assert.equal(authority.gamesToWin, 3, 'a mid-rally READY cannot change the format');
    assert.deepEqual(authority.ready, [false, false], 'starting a match clears stale consent');
});

test('leaving before the first serve returns to the lobby instead of awarding a win', () => {
    const authority = new MatchAuthority();
    assert.equal(authority.forfeit(1), false, 'WAITING is not a forfeit');
    assert.equal(authority.phase, Phase.WAITING);

    authority.setReady(0, 1);
    authority.setReady(1, 1);
    assert.equal(authority.phase, Phase.WELCOME);
    assert.equal(authority.forfeit(1), false, 'WELCOME is not a forfeit');
    assert.equal(authority.phase, Phase.WAITING);
    assert.deepEqual(authority.scores, [0, 0]);
    assert.deepEqual(authority.games, [0, 0]);
});

test('disconnect during the pre-match countdown resets to the lobby', () => {
    const authority = new MatchAuthority();
    authority.setReady(0, 3);
    authority.setReady(1, 1);
    assert.equal(authority.phase, Phase.WELCOME);
    authority.onDisconnect(1);
    assert.equal(authority.phase, Phase.WAITING);
    assert.equal(authority.connected[1], false);
    assert.equal(authority.gamesToWin, 3);
});

test('server slot rotates every two points and every point after 10:10', () => {
    const authority = new MatchAuthority();
    authority.scores = [0, 0];
    assert.equal(authority.calculateServer(), 0);
    authority.scores = [1, 1];
    assert.equal(authority.calculateServer(), 1);
    authority.scores = [10, 10];
    const before = authority.calculateServer();
    authority.scores = [11, 10];
    assert.equal(authority.calculateServer(), otherSlot(before));
});

test('invalid hits are rejected before touching match state', () => {
    const authority = new MatchAuthority();
    authority.setReady(0, 1);
    authority.setReady(1, 1);
    authority.update(1.0);
    assert.equal(authority.onHit(0, hit(1, { velocity: [999, 0, 0] })), false);
    assert.equal(authority.onHit(0, hit(1, { position: [0, 99, 0] })), false);
    assert.equal(authority.onHit(0, hit(1, { spin: [Number.NaN, 0, 0] })), false);
    assert.equal(authority.phase, Phase.WAITING_SERVE);
});

test('connection table caps unauthenticated source addresses', async () => {
    const { RelayServer } = await import('../dist/relay.js');
    const { PacketType: Types, writeHeader: header } = await import('../dist/protocol.js');
    const relay = new RelayServer({ port: 0, bind: '127.0.0.1', maxConnections: 2 });
    const port = await relay.start();
    const sockets = Array.from({ length: 3 }, () => dgram.createSocket('udp4'));
    try {
        for (const socket of sockets) {
            socket.send(header(Types.JOIN, 0, 1234, 1), port, '127.0.0.1');
        }
        await new Promise((resolve) => setTimeout(resolve, 100));
        assert.equal(relay.connectionCount, 2);
    } finally {
        for (const socket of sockets) {
            socket.close();
        }
        relay.stop();
    }
});

test('pre-game LEAVE frees the seat without awarding a forfeit win', async () => {
    const { RelayServer } = await import('../dist/relay.js');
    const {
        Flag: Flags,
        MessageType: Messages,
        PacketType: Types,
        parseHeader: parse,
        payloadOffset: bodyOffset,
        writeHeader: header,
    } = await import('../dist/protocol.js');
    const relay = new RelayServer({ port: 0, bind: '127.0.0.1' });
    const port = await relay.start();
    const sockets = [dgram.createSocket('udp4'), dgram.createSocket('udp4')];
    const inboxes = [[], []];
    sockets.forEach((socket, index) => {
        socket.on('message', (data) => inboxes[index].push(data));
    });
    const waitFor = (index, predicate, timeoutMs = 2000) =>
        new Promise((resolve, reject) => {
            const started = Date.now();
            const poll = () => {
                const hit = inboxes[index].find((data) => predicate(parse(data), data));
                if (hit) {
                    resolve(hit);
                } else if (Date.now() - started > timeoutMs) {
                    reject(new Error('timeout waiting for relay packet'));
                } else {
                    setTimeout(poll, 20);
                }
            };
            poll();
        });
    const matchPhase = (data) => {
        const packetHeader = parse(data);
        if (packetHeader?.type !== Types.DATA) {
            return null;
        }
        const reliable = (packetHeader.flags & Flags.RELIABLE) !== 0;
        const offset = bodyOffset(reliable);
        return data.length > offset && data[offset] === Messages.MATCH ? data[offset + 1] : null;
    };
    try {
        sockets[0].send(header(Types.CREATE, 0, 0, 1), port, '127.0.0.1');
        const created = await waitFor(0, (packetHeader) => packetHeader?.type === Types.ROOM);
        const createdRoom = parse(created).room;
        assert.ok(createdRoom >= 1000 && createdRoom <= 9999);
        sockets[1].send(header(Types.JOIN, 0, createdRoom, 2), port, '127.0.0.1');
        await waitFor(1, (packetHeader) => packetHeader?.type === Types.ROOM);
        await waitFor(0, (packetHeader) => packetHeader?.type === Types.PEER_JOINED);

        sockets[1].send(header(Types.LEAVE, 1, createdRoom, 3), port, '127.0.0.1');
        await waitFor(0, (packetHeader) => packetHeader?.type === Types.PEER_LEFT);
        await new Promise((resolve) => setTimeout(resolve, 300));
        const phases = inboxes[0].map(matchPhase).filter((phase) => phase !== null);
        assert.ok(phases.length > 0);
        assert.ok(
            phases.every((phase) => phase === 0),
            'pre-game leave never reaches GAME_OVER',
        );

        // The freed guest slot accepts the next opponent without a new room.
        const replacement = dgram.createSocket('udp4');
        sockets.push(replacement);
        inboxes.push([]);
        replacement.on('message', (data) => inboxes[2].push(data));
        replacement.send(header(Types.JOIN, 0, createdRoom, 4), port, '127.0.0.1');
        const room = await waitFor(2, (packetHeader) => packetHeader?.type === Types.ROOM);
        assert.equal(parse(room).slot, 1);
    } finally {
        for (const socket of sockets) {
            socket.close();
        }
        relay.stop();
    }
});

test('duplicate CREATE is idempotent and keeps the same slot', async () => {
    const { RelayServer } = await import('../dist/relay.js');
    const {
        PacketType: Types,
        parseHeader: parse,
        writeHeader: header,
    } = await import('../dist/protocol.js');
    const relay = new RelayServer({ port: 0, bind: '127.0.0.1' });
    const port = await relay.start();
    const socket = (await import('node:dgram')).createSocket('udp4');
    const inbox = [];
    socket.on('message', (data) => inbox.push(parse(data)));
    try {
        const create = header(Types.CREATE, 0, 0, 1);
        socket.send(create, port, '127.0.0.1');
        const waitRoom = () =>
            new Promise((resolve) => {
                const started = Date.now();
                const poll = () => {
                    const room = inbox.find((entry) => entry?.type === Types.ROOM);
                    if (room) {
                        resolve(room);
                    } else if (Date.now() - started > 3000) {
                        resolve(null);
                    } else {
                        setTimeout(poll, 20);
                    }
                };
                poll();
            });
        const first = await waitRoom();
        assert.ok(first, 'first CREATE answers with ROOM');
        assert.ok(first.room >= 1000 && first.room <= 9999, 'relay allocates a four-digit room');
        inbox.length = 0;
        socket.send(create, port, '127.0.0.1');
        const second = await waitRoom();
        assert.ok(second, 'repeated CREATE still answers');
        assert.equal(second.room, first.room, 'same room code');
        assert.equal(second.slot, first.slot, 'same slot');
        assert.equal(relay.roomCount, 1, 'no extra room is allocated');
    } finally {
        socket.close();
        relay.stop();
    }
});

test('password rooms and the lobby room list', async () => {
    const { RelayServer } = await import('../dist/relay.js');
    const {
        ErrorReason,
        PacketType: Types,
        parseHeader: parse,
    } = await import('../dist/protocol.js');
    const header = writeHeader;
    const relay = new RelayServer({ port: 0, bind: '127.0.0.1' });
    const port = await relay.start();
    const sockets = Array.from({ length: 3 }, () => dgram.createSocket('udp4'));
    const inboxes = [[], [], []];
    sockets.forEach((socket, index) => {
        socket.on('message', (data) => inboxes[index].push(data));
    });
    const waitFor = (index, predicate, timeoutMs = 3000) =>
        new Promise((resolve, reject) => {
            const started = Date.now();
            const poll = () => {
                const hit = inboxes[index].find((data) => predicate(parse(data), data));
                if (hit) {
                    resolve(hit);
                } else if (Date.now() - started > timeoutMs) {
                    reject(new Error('timeout waiting for relay packet'));
                } else {
                    setTimeout(poll, 20);
                }
            };
            poll();
        });
    try {
        sockets[0].send(
            Buffer.concat([header(Types.CREATE, 0, 0, 1), writeString8('open-sesame')]),
            port,
            '127.0.0.1',
        );
        const roomPacket = await waitFor(0, (packetHeader) => packetHeader?.type === Types.ROOM);
        const room = parse(roomPacket).room;

        sockets[1].send(
            Buffer.concat([header(Types.JOIN, 0, room, 2), writeString8('wrong')]),
            port,
            '127.0.0.1',
        );
        const error = await waitFor(1, (packetHeader) => packetHeader?.type === Types.ERROR);
        assert.equal(error.readUInt8(17), ErrorReason.WRONG_PASSWORD);

        sockets[2].send(header(Types.LIST, 0, 0, 3), port, '127.0.0.1');
        const list = await waitFor(2, (packetHeader) => packetHeader?.type === Types.ROOM_LIST);
        const count = list.readUInt16BE(17);
        assert.equal(count, 1);
        assert.equal(list.readUInt16BE(19), room);
        assert.equal(list.readUInt8(21) & 1, 1, 'password flag is advertised');
        assert.equal(list.readUInt8(22), 1, 'one connected player');

        sockets[1].send(
            Buffer.concat([header(Types.JOIN, 0, room, 4), writeString8('open-sesame')]),
            port,
            '127.0.0.1',
        );
        const joined = await waitFor(1, (packetHeader) => packetHeader?.type === Types.ROOM);
        assert.equal(parse(joined).slot, 1);
    } finally {
        for (const socket of sockets) {
            socket.close();
        }
        relay.stop();
    }
});

test('leaving while the opponent is offline still finalizes the match', async () => {
    const { RelayServer } = await import('../dist/relay.js');
    const {
        MessageType: Messages,
        PacketType: Types,
        parseHeader: parse,
        writeHeader: write,
    } = await import('../dist/protocol.js');
    const relay = new RelayServer({ port: 0, bind: '127.0.0.1' });
    const port = await relay.start();
    const host = dgram.createSocket('udp4');
    const guest = dgram.createSocket('udp4');
    const hostInbox = [];
    const guestInbox = [];
    host.on('message', (data) => hostInbox.push(data));
    guest.on('message', (data) => guestInbox.push(data));
    const sendData = (socket, slot, room, seq, order, message, body = Buffer.alloc(0)) => {
        const orderBytes = Buffer.allocUnsafe(4);
        orderBytes.writeUInt32BE(order >>> 0, 0);
        socket.send(
            Buffer.concat([
                write(Types.DATA, slot, room, seq, 1),
                orderBytes,
                Buffer.from([message]),
                body,
            ]),
            port,
            '127.0.0.1',
        );
    };
    const waitFor = (inbox, predicate, timeoutMs = 3000) =>
        new Promise((resolve, reject) => {
            const started = Date.now();
            const poll = () => {
                const hit = inbox.find((data) => predicate(parse(data), data));
                if (hit) {
                    resolve(hit);
                } else if (Date.now() - started > timeoutMs) {
                    reject(new Error('timeout waiting for relay packet'));
                } else {
                    setTimeout(poll, 20);
                }
            };
            poll();
        });
    const tokenOf = (packet) => {
        const length = packet.readUInt8(17);
        return packet.subarray(18, 18 + length).toString('utf8');
    };
    try {
        host.send(write(Types.CREATE, 0, 0, 1), port, '127.0.0.1');
        const hostRoom = await waitFor(hostInbox, (h) => h?.type === Types.ROOM);
        const room = parse(hostRoom).room;
        guest.send(write(Types.JOIN, 0, room, 2), port, '127.0.0.1');
        const guestRoom = await waitFor(guestInbox, (h) => h?.type === Types.ROOM);
        const guestToken = tokenOf(guestRoom);
        assert.ok(guestToken.length === 32);

        sendData(host, 0, room, 10, 1, Messages.READY, Buffer.from([1]));
        sendData(guest, 1, room, 11, 1, Messages.READY, Buffer.from([1]));
        await waitFor(hostInbox, (h) => h?.type === Types.DATA, 3000).catch((error) => {
            throw new Error(`${error.message} (waiting for first MATCH)`);
        });
        // Keep the host alive while the guest's heartbeat goes silent.
        const heartbeat = setInterval(() => {
            host.send(write(Types.PING, 0, room, 12), port, '127.0.0.1');
        }, 1000);
        await waitFor(
            hostInbox,
            (h, _data) => {
                if (h?.type !== Types.PEER_LEFT) return false;
                return true;
            },
            6000,
        ).catch((error) => {
            throw new Error(`${error.message} (waiting for PEER_LEFT)`);
        });
        clearInterval(heartbeat);

        host.send(write(Types.LEAVE, 0, room, 13), port, '127.0.0.1');
        await new Promise((resolve) => setTimeout(resolve, 150));
        const replacement = dgram.createSocket('udp4');
        const replacementInbox = [];
        replacement.on('message', (data) => replacementInbox.push(data));
        try {
            replacement.send(
                Buffer.concat([
                    write(Types.RECONNECT, 0, room, 14),
                    (() => {
                        const bytes = Buffer.from(guestToken, 'utf8');
                        return Buffer.concat([Buffer.from([bytes.length]), bytes]);
                    })(),
                ]),
                port,
                '127.0.0.1',
            );
            await waitFor(replacementInbox, (h) => h?.type === Types.ROOM, 3000).catch((error) => {
                throw new Error(`${error.message} (waiting for reconnect ROOM)`);
            });
            const gameOver = await waitFor(
                replacementInbox,
                (h, data) => {
                    if (h?.type !== Types.DATA) return false;
                    const reliable = (data.readUInt8(12) & 1) !== 0;
                    const messageOffset = reliable ? 21 : 17;
                    const phaseOffset = messageOffset + 1;
                    return (
                        data.length > phaseOffset &&
                        data.readUInt8(messageOffset) === Messages.MATCH &&
                        data.readUInt8(phaseOffset) === 5
                    );
                },
                3000,
            ).catch((error) => {
                throw new Error(`${error.message} (waiting for reconnect GAME_OVER)`);
            });
            assert.ok(gameOver, 'the reconnecting guest receives the final GAME_OVER state');
        } finally {
            replacement.close();
        }
    } finally {
        host.close();
        guest.close();
        relay.stop();
    }
});
