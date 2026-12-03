/**
 * One ordered stream per direction. ACKs terminate at the next hop, so a lost
 * downstream ACK can never apply an upstream event twice. A gap is never
 * skipped silently: once the window or the retransmit deadline is exhausted the
 * channel reports failure and the session is rebuilt.
 */

export const WINDOW = 256;
export const RETRY_US = 120_000;
export const TIMEOUT_US = 8_000_000;

export interface ChannelPump {
    deliver(data: Buffer): void;
    ackRequired(seq: number): void;
    retransmit(data: Buffer): void;
}

interface PendingPacket {
    readonly data: Buffer;
    readonly started: number;
    next: number;
}

export function advance(value: number): number {
    return value === 0xff_ff_ff_ff ? 1 : value + 1;
}

/** Serial-number comparison that survives u32 wrap-around. */
export function newer(value: number, previous: number): boolean {
    const distance = (value - previous) >>> 0;
    return distance > 0 && distance < 0x80_00_00_00;
}

export class ReliableChannel {
    #pump: ChannelPump;
    #sendOrder = 0;
    #receiveOrder = 1;
    #failed = false;
    readonly #pending = new Map<number, PendingPacket>();
    readonly #inbox = new Map<number, Buffer>();

    constructor(pump: ChannelPump) {
        this.#pump = pump;
    }

    get failed(): boolean {
        return this.#failed;
    }

    reset(): void {
        this.#sendOrder = 0;
        this.#receiveOrder = 1;
        this.#failed = false;
        this.#pending.clear();
        this.#inbox.clear();
    }

    nextOrder(): number {
        this.#sendOrder = advance(this.#sendOrder);
        return this.#sendOrder;
    }

    track(seq: number, data: Buffer, now: number): void {
        if (this.#pending.size >= WINDOW) {
            this.#failed = true;
            return;
        }
        this.#pending.set(seq, { data, started: now, next: now + RETRY_US });
    }

    acknowledge(seq: number): void {
        this.#pending.delete(seq);
    }

    receive(data: Buffer, seq: number, order: number): void {
        if (order === 0) {
            return;
        }
        if (order !== this.#receiveOrder && !newer(order, this.#receiveOrder)) {
            this.#pump.ackRequired(seq);
            return;
        }
        if (order !== this.#receiveOrder && (order - this.#receiveOrder) >>> 0 >= WINDOW) {
            return; // Never ACK data we cannot retain.
        }
        this.#pump.ackRequired(seq);
        if (order !== this.#receiveOrder) {
            if (!this.#inbox.has(order)) {
                this.#inbox.set(order, data);
            }
            return;
        }
        this.#receiveOrder = advance(this.#receiveOrder);
        this.#pump.deliver(data);
        for (;;) {
            const next = this.#inbox.get(this.#receiveOrder);
            if (next === undefined) {
                return;
            }
            this.#inbox.delete(this.#receiveOrder);
            this.#receiveOrder = advance(this.#receiveOrder);
            this.#pump.deliver(next);
        }
    }

    /** Earliest pending retransmit deadline, or Infinity when nothing is queued. */
    nextRetryUs(): number {
        let earliest = Number.POSITIVE_INFINITY;
        for (const record of this.#pending.values()) {
            if (record.next < earliest) {
                earliest = record.next;
            }
        }
        return earliest;
    }

    poll(now: number): void {
        for (const record of this.#pending.values()) {
            if (now - record.started >= TIMEOUT_US) {
                this.#failed = true;
                return; // Never silently drop a gap and strand the ordered stream.
            }
            if (now >= record.next) {
                record.next = now + RETRY_US;
                this.#pump.retransmit(record.data);
            }
        }
    }
}
