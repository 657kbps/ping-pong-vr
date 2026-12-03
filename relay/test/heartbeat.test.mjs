// End-to-end heartbeat behaviour: a peer that stops sending its 1 Hz PING is
// declared gone after PEER_TIMEOUT_US, and the survivor is told with a grace
// window instead of the match hanging forever.

import assert from 'node:assert/strict';
import dgram from 'node:dgram';
import test from 'node:test';
import { PacketType, parseHeader, writeHeader } from '../dist/protocol.js';
import { HEARTBEAT_INTERVAL_US, PEER_TIMEOUT_US, RelayServer } from '../dist/relay.js';

/** UDP client that records every packet it receives. */
function client() {
    const socket = dgram.createSocket('udp4');
    const inbox = [];
    socket.on('message', (data) => inbox.push({ data, header: parseHeader(data) }));
    return {
        socket,
        inbox,
        send(buffer, port) {
            socket.send(buffer, port, '127.0.0.1');
        },
        // dgram binds implicitly on the first send; binding here again throws.
        waitFor(predicate, timeoutMs = 4000) {
            return new Promise((resolve, reject) => {
                const started = Date.now();
                const poll = () => {
                    const hit = inbox.find((entry) => predicate(entry.header));
                    if (hit) {
                        resolve(hit);
                        return;
                    }
                    if (Date.now() - started > timeoutMs) {
                        reject(new Error('timeout waiting for packet'));
                        return;
                    }
                    setTimeout(poll, 20);
                };
                poll();
            });
        },
        close() {
            try {
                socket.close();
            } catch {
                // Already closed.
            }
        },
    };
}

test('three missed heartbeats mark the peer disconnected with a grace window', async () => {
    assert.equal(PEER_TIMEOUT_US, 3 * HEARTBEAT_INTERVAL_US);

    const relay = new RelayServer({ port: 0, bind: '127.0.0.1' });
    const port = await relay.start();
    const host = client();
    const guest = client();
    try {
        host.send(writeHeader(PacketType.CREATE, 0, 0, 1), port);
        const created = await host.waitFor((header) => header?.type === PacketType.ROOM);
        const room = created.header.room;
        assert.ok(room >= 1000 && room <= 9999);

        guest.send(writeHeader(PacketType.JOIN, 0, room, 2), port);
        await guest.waitFor((header) => header?.type === PacketType.ROOM);
        await host.waitFor((header) => header?.type === PacketType.PEER_JOINED);

        // Host keeps heartbeating so only the silent guest can expire.
        const heartbeat = setInterval(() => {
            host.send(writeHeader(PacketType.PING, 0, room, 3), port);
        }, HEARTBEAT_INTERVAL_US / 1000);

        const left = await host.waitFor(
            (header) => header?.type === PacketType.PEER_LEFT,
            PEER_TIMEOUT_US / 1000 + 4000,
        );
        clearInterval(heartbeat);

        assert.equal(left.header?.room, room);
        assert.equal(left.header?.seq > 0, true);
        // A transient drop keeps the slot reclaimable for the full grace window.
        assert.equal(left.data.readUInt32BE(18), 45_000);
    } finally {
        host.close();
        guest.close();
        relay.stop();
    }
});

test('an idle relay schedules no wakeups at all', async () => {
    const relay = new RelayServer({ port: 0, bind: '127.0.0.1' });
    await relay.start();
    try {
        await new Promise((resolve) => setTimeout(resolve, 300));
        assert.equal(relay.wakeups, 0, 'nothing to wait for means no timer');
        assert.equal(relay.roomCount, 0);

        const socket = dgram.createSocket('udp4');
        try {
            socket.send(writeHeader(PacketType.CREATE, 0, 0, 1), relay.port, '127.0.0.1');
            await new Promise((resolve) => setTimeout(resolve, 300));
            assert.ok(relay.wakeups > 0, 'a live room re-arms the snapshot/liveness timers');
        } finally {
            socket.close();
        }
    } finally {
        relay.stop();
    }
});
