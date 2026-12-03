/**
 * Server-side table-tennis score and phase authority. It never simulates the
 * ball: clients report authoritative hit/contact events and this reducer decides
 * score, server and phase transitions.
 */

import {
    BALL_MAX_SPEED,
    BALL_MAX_SPIN,
    ROOM_HALF_X,
    ROOM_HALF_Z,
    SIDE_AI,
    SIDE_PLAYER,
} from './constants.js';
import { BallEvent, type BallEventData, type BallHit } from './protocol.js';

export const Phase = {
    WAITING: 0,
    WELCOME: 1,
    WAITING_SERVE: 2,
    RALLY: 3,
    POINT: 4,
    GAME_OVER: 5,
    PAUSED: 6,
} as const;

export const Reason = {
    NONE: 0,
    ILLEGAL_SERVE: 1,
    SERVE_FAULT: 2,
    OWN_SIDE: 3,
    DOUBLE_BOUNCE: 4,
    EDGE_OUT: 5,
    RECEIVER_MISS: 6,
    BALL_OUT: 7,
    LET_NET: 8,
    RECONNECT: 9,
    FORFEIT: 10,
    DOUBLE_HIT: 11,
    VOLLEY: 12,
    RALLY_TIMEOUT: 13,
} as const;

export type Slot = 0 | 1;

const WELCOME_TIME = 0.8;
const POINT_PAUSE = 2.0;
const LET_PAUSE = 1.5;
const SERVE_TIMEOUT = 8.0;
// Match single-player: an endless/stuck AI rally must not hang the room.
const RALLY_TIMEOUT = 25.0;
const WIN_SCORE = 11;
const PLAYABLE_PHASES: readonly number[] = [Phase.WAITING_SERVE, Phase.RALLY, Phase.POINT];
const FORFEIT_PHASES: readonly number[] = [...PLAYABLE_PHASES, Phase.PAUSED];
const VALID_WINS: readonly number[] = [1, 3, 4];

export function otherSlot(slot: Slot): Slot {
    return slot === 0 ? 1 : 0;
}

export function isSlot(value: number): value is Slot {
    return value === 0 || value === 1;
}

export class MatchAuthority {
    gamesToWin = 1;
    phase: number = Phase.WAITING;
    serverSlot: Slot = 0;
    scores: [number, number] = [0, 0];
    games: [number, number] = [0, 0];
    rallyId = 0;
    reason: number = Reason.NONE;
    dirty = true;
    connected: [boolean, boolean] = [true, true];
    ready: [boolean, boolean] = [false, false];

    lastHitterSlot = -1;
    ballOwnerSlot = -1;
    lastStrokeId = 0;

    #serveNetTouch = false;
    #servePending = false;
    #serveFirstOwnBounce = false;
    #bouncesSinceHit = 0;
    #lastBounceSide = 0;
    #timer = 0;
    #serveTimer = 0;
    #rallyTimer = 0;
    #gameResetPending = false;
    #finished = false;

    constructor(wins = 1) {
        this.setup(wins);
    }

    setup(wins = 1): void {
        this.gamesToWin = VALID_WINS.includes(wins) ? wins : 1;
        this.phase = Phase.WAITING;
        this.serverSlot = 0;
        this.scores = [0, 0];
        this.games = [0, 0];
        this.rallyId = 0;
        this.reason = Reason.NONE;
        this.dirty = true;
        this.connected = [true, true];
        this.ready = [false, false];
        this.lastHitterSlot = -1;
        this.ballOwnerSlot = -1;
        this.lastStrokeId = 0;
        this.#serveNetTouch = false;
        this.#servePending = false;
        this.#serveFirstOwnBounce = false;
        this.#bouncesSinceHit = 0;
        this.#lastBounceSide = 0;
        this.#timer = 0;
        this.#serveTimer = 0;
        this.#rallyTimer = 0;
        this.#gameResetPending = false;
        this.#finished = false;
    }

    setReady(slot: Slot, wins = 1): void {
        // READY is a lobby/reconnect/rematch handshake. Ignore it during a live
        // rally so a late or malicious packet cannot rewrite the format, and
        // only the host's waiting-lobby READY selects the match length.
        if (
            this.phase !== Phase.WAITING &&
            this.phase !== Phase.PAUSED &&
            this.phase !== Phase.GAME_OVER
        ) {
            return;
        }
        if (
            this.phase === Phase.WAITING &&
            slot === 0 &&
            VALID_WINS.includes(wins) &&
            this.gamesToWin !== wins
        ) {
            this.gamesToWin = wins;
            this.dirty = true;
        }
        this.ready[slot] = true;
        if (this.phase === Phase.WAITING && this.ready[0] && this.ready[1]) {
            if (this.connected[0] && this.connected[1]) {
                this.startMatch();
            }
        } else if (this.phase === Phase.PAUSED && this.ready[0] && this.ready[1]) {
            if (this.connected[0] && this.connected[1]) {
                this.resumeAfterReconnect();
            }
        } else if (this.phase === Phase.GAME_OVER && this.ready[0] && this.ready[1]) {
            // Rematch in the same room: both players explicitly choose
            // 重新开始. A reconnect alone never sends READY here.
            if (this.connected[0] && this.connected[1]) {
                this.startMatch();
            }
        }
    }

    onDisconnect(slot: Slot): void {
        this.connected[slot] = false;
        this.ready[slot] = false;
        if (this.phase === Phase.WELCOME) {
            // The countdown belongs to the pre-match lobby; do not let a brief
            // drop turn into a paused "match" that never began.
            this.returnToLobby();
        } else if (PLAYABLE_PHASES.includes(this.phase)) {
            if (this.#finished) {
                // The winning point is already on the board; keep that result
                // instead of turning the final pause into a reconnect pause.
                this.phase = Phase.GAME_OVER;
                this.ready = [false, false];
                this.ballOwnerSlot = -1;
            } else {
                this.phase = Phase.PAUSED;
                this.reason = Reason.RECONNECT;
                // Both players must explicitly confirm again after a pause;
                // one player's pre-disconnect READY must not resume the match.
                this.ready = [false, false];
            }
            this.dirty = true;
        }
    }

    onReconnect(slot: Slot): void {
        this.connected[slot] = true;
        this.ready[slot] = false;
        if (this.phase === Phase.PAUSED) {
            this.reason = Reason.RECONNECT;
            this.dirty = true;
        }
    }

    /**
     * End the match for a missing player. Returns false before the first serve
     * (or after the result) so leaving the lobby cannot fabricate a 1:0 win.
     */
    forfeit(slot: Slot): boolean {
        if (this.#finished) {
            // A leave/timeout during the winning point's pause must not award
            // the match to the player who just lost it.
            if (this.phase !== Phase.GAME_OVER) {
                this.phase = Phase.GAME_OVER;
                this.ready = [false, false];
                this.ballOwnerSlot = -1;
                this.dirty = true;
            }
            return false;
        }
        if (this.phase === Phase.GAME_OVER || this.phase === Phase.WAITING) {
            return false;
        }
        if (this.phase === Phase.WELCOME) {
            this.returnToLobby();
            return false;
        }
        if (!FORFEIT_PHASES.includes(this.phase)) {
            return false;
        }
        const winner = otherSlot(slot);
        this.games[winner] = this.gamesToWin;
        this.phase = Phase.GAME_OVER;
        this.reason = Reason.FORFEIT;
        this.ballOwnerSlot = -1;
        this.#finished = true;
        this.ready = [false, false];
        this.dirty = true;
        return true;
    }

    /** Reset a room to its lobby state while preserving connection flags. */
    returnToLobby(): void {
        const connected = this.connected;
        this.setup(this.gamesToWin);
        this.connected = connected;
        this.dirty = true;
    }

    update(delta: number): void {
        if (
            this.phase === Phase.WAITING ||
            this.phase === Phase.PAUSED ||
            this.phase === Phase.GAME_OVER
        ) {
            return;
        }
        if (this.phase === Phase.WELCOME) {
            this.#timer -= delta;
            if (this.#timer <= 0) {
                this.beginServe();
            }
            return;
        }
        if (this.phase === Phase.WAITING_SERVE) {
            this.#serveTimer += delta;
            if (this.#serveTimer > SERVE_TIMEOUT) {
                // The server never put the ball in play. Replay the serve without
                // awarding a point; a missed toss must not stall the match.
                this.beginServe();
            }
            return;
        }
        if (this.phase === Phase.RALLY) {
            this.#rallyTimer += delta;
            if (this.#rallyTimer > RALLY_TIMEOUT) {
                // Parity with single-player: a rally that never resolves (ball
                // stuck / both players returning forever) is replayed as a let.
                this.callLet(Reason.RALLY_TIMEOUT);
            }
            return;
        }
        if (this.phase === Phase.POINT) {
            this.#timer -= delta;
            if (this.#timer > 0) {
                return;
            }
            if (this.#finished) {
                this.phase = Phase.GAME_OVER;
                this.ready = [false, false];
                this.dirty = true;
                return;
            }
            if (this.#gameResetPending) {
                this.scores = [0, 0];
                this.#gameResetPending = false;
            }
            this.beginServe();
        }
    }

    onHit(slot: Slot, data: BallHit): boolean {
        if (!(this.connected[slot] && validHit(data))) {
            return false;
        }
        if (this.phase === Phase.WAITING_SERVE) {
            if (slot !== this.serverSlot) {
                return false;
            }
            this.phase = Phase.RALLY;
            this.#servePending = true;
            this.#serveNetTouch = false;
            this.#serveFirstOwnBounce = false;
            this.#bouncesSinceHit = 0;
            this.#lastBounceSide = 0;
            this.lastHitterSlot = slot;
            this.lastStrokeId = data.strokeId >>> 0;
            this.ballOwnerSlot = otherSlot(slot);
            this.#serveTimer = 0;
            this.#rallyTimer = 0;
            this.reason = Reason.NONE;
            this.dirty = true;
            return true;
        }
        if (this.phase !== Phase.RALLY) {
            return false;
        }
        if (slot === this.lastHitterSlot) {
            // The owner is always the other slot, so a repeat hit can only be
            // observed before the ball-owner check.
            this.awardPoint(otherSlot(slot), Reason.DOUBLE_HIT);
            return false;
        }
        if (slot !== this.ballOwnerSlot) {
            return false;
        }
        if (this.#bouncesSinceHit < 1 || this.#lastBounceSide !== this.sideForSlot(slot)) {
            this.awardPoint(otherSlot(slot), Reason.VOLLEY);
            return false;
        }
        this.lastHitterSlot = slot;
        this.lastStrokeId = data.strokeId >>> 0;
        this.ballOwnerSlot = otherSlot(slot);
        this.#servePending = false;
        this.#serveFirstOwnBounce = false;
        this.#bouncesSinceHit = 0;
        this.#lastBounceSide = 0;
        this.#rallyTimer = 0;
        this.reason = Reason.NONE;
        this.dirty = true;
        return true;
    }

    onEvent(slot: Slot, data: BallEventData): boolean {
        if (this.phase !== Phase.RALLY || slot !== this.ballOwnerSlot || !this.connected[slot]) {
            return false;
        }
        const { kind, side, position, speed } = data;
        if (side !== -1 && side !== 1) {
            return false;
        }
        if (!(position.every(Number.isFinite) && Number.isFinite(speed))) {
            return false;
        }
        const canonicalSide = slot === 0 ? side : -side;
        switch (kind) {
            case BallEvent.TABLE_BOUNCE:
                this.handleTableBounce(canonicalSide);
                return true;
            case BallEvent.TABLE_EDGE: {
                const hitter = this.lastHitter();
                if (hitter === null) {
                    return false;
                }
                if (
                    this.#bouncesSinceHit === 0 ||
                    this.#lastBounceSide !== this.sideForSlot(otherSlot(hitter))
                ) {
                    this.awardPoint(otherSlot(hitter), Reason.EDGE_OUT);
                }
                return true;
            }
            case BallEvent.NET:
                if (this.#servePending) {
                    this.#serveNetTouch = true;
                }
                return true;
            case BallEvent.FLOOR:
            case BallEvent.OUT: {
                const hitter = this.lastHitter();
                if (hitter === null) {
                    return false;
                }
                const receiver = otherSlot(hitter);
                if (
                    this.#bouncesSinceHit >= 1 &&
                    this.#lastBounceSide === this.sideForSlot(receiver)
                ) {
                    this.awardPoint(hitter, Reason.RECEIVER_MISS);
                } else {
                    this.awardPoint(receiver, Reason.BALL_OUT);
                }
                return true;
            }
            default:
                return false;
        }
    }

    handleTableBounce(side: number): void {
        const serverSide = this.sideForSlot(this.serverSlot);
        if (this.#servePending) {
            if (this.#bouncesSinceHit === 0) {
                if (side === serverSide) {
                    this.#serveFirstOwnBounce = true;
                    this.#bouncesSinceHit = 1;
                    this.#lastBounceSide = side;
                } else {
                    this.awardPoint(otherSlot(this.serverSlot), Reason.ILLEGAL_SERVE);
                }
                return;
            }
            if (this.#bouncesSinceHit === 1 && this.#serveFirstOwnBounce) {
                if (side === this.sideForSlot(otherSlot(this.serverSlot))) {
                    if (this.#serveNetTouch) {
                        this.callLet();
                        return;
                    }
                    this.#servePending = false;
                    this.#serveFirstOwnBounce = false;
                    this.#bouncesSinceHit = 1;
                    this.#lastBounceSide = side;
                } else if (side === serverSide) {
                    this.awardPoint(otherSlot(this.serverSlot), Reason.SERVE_FAULT);
                }
            }
            return;
        }
        this.#bouncesSinceHit += 1;
        this.#lastBounceSide = side;
        const hitter = this.lastHitter();
        if (hitter === null) {
            return;
        }
        if (side === this.sideForSlot(hitter)) {
            this.awardPoint(otherSlot(hitter), Reason.OWN_SIDE);
        } else if (side === this.sideForSlot(otherSlot(hitter)) && this.#bouncesSinceHit >= 2) {
            this.awardPoint(hitter, Reason.DOUBLE_BOUNCE);
        }
    }

    startMatch(): void {
        this.scores = [0, 0];
        this.games = [0, 0];
        this.serverSlot = 0;
        this.rallyId = 0;
        this.reason = Reason.NONE;
        this.#finished = false;
        this.#rallyTimer = 0;
        this.#gameResetPending = false;
        this.ready = [false, false];
        this.phase = Phase.WELCOME;
        this.#timer = WELCOME_TIME;
        this.dirty = true;
    }

    resumeAfterReconnect(): void {
        if (this.#finished) {
            this.phase = Phase.GAME_OVER;
            this.ready = [false, false];
            this.dirty = true;
            return;
        }
        if (this.#gameResetPending) {
            this.scores = [0, 0];
            this.#gameResetPending = false;
        }
        this.reason = Reason.RECONNECT;
        this.phase = Phase.WELCOME;
        this.#timer = WELCOME_TIME;
        this.#servePending = false;
        this.#serveFirstOwnBounce = false;
        this.#bouncesSinceHit = 0;
        this.#lastBounceSide = 0;
        this.lastHitterSlot = -1;
        this.ballOwnerSlot = -1;
        this.#rallyTimer = 0;
        this.dirty = true;
    }

    beginServe(): void {
        this.#serveNetTouch = false;
        this.lastStrokeId = 0;
        this.phase = Phase.WAITING_SERVE;
        this.serverSlot = this.calculateServer();
        this.rallyId += 1;
        this.#servePending = false;
        this.#serveFirstOwnBounce = false;
        this.#bouncesSinceHit = 0;
        this.#lastBounceSide = 0;
        this.lastHitterSlot = -1;
        this.ballOwnerSlot = this.serverSlot;
        this.#serveTimer = 0;
        this.#rallyTimer = 0;
        this.reason = Reason.NONE;
        this.dirty = true;
    }

    awardPoint(winnerSlot: Slot, pointReason: number): void {
        this.scores[winnerSlot] += 1;
        this.reason = pointReason;
        this.ballOwnerSlot = -1;
        this.#servePending = false;
        const gameWon =
            Math.max(this.scores[0], this.scores[1]) >= WIN_SCORE &&
            Math.abs(this.scores[0] - this.scores[1]) >= 2;
        if (gameWon) {
            this.games[winnerSlot] += 1;
            if (this.games[winnerSlot] >= this.gamesToWin) {
                this.#finished = true;
            } else {
                this.#gameResetPending = true;
            }
        }
        this.phase = Phase.POINT;
        this.#timer = POINT_PAUSE;
        this.#rallyTimer = 0;
        this.dirty = true;
    }

    callLet(pointReason: number = Reason.LET_NET): void {
        this.reason = pointReason;
        this.phase = Phase.POINT;
        this.#timer = LET_PAUSE;
        this.ballOwnerSlot = -1;
        this.#servePending = false;
        this.#rallyTimer = 0;
        this.dirty = true;
    }

    calculateServer(): Slot {
        const total = this.scores[0] + this.scores[1];
        const divisor = this.scores[0] >= 10 && this.scores[1] >= 10 ? 1 : 2;
        return ((Math.floor(total / divisor) + this.games[0] + this.games[1]) % 2) as Slot;
    }

    /**
     * Absolute time (µs) at which update() must run again, or Infinity when the
     * phase needs no timer. Lets the relay sleep until the next real deadline
     * instead of polling on a fixed tick.
     */
    nextDeadlineUs(now: number): number {
        if (this.phase === Phase.WELCOME || this.phase === Phase.POINT) {
            return now + Math.max(0, this.#timer) * 1_000_000;
        }
        if (this.phase === Phase.WAITING_SERVE) {
            return now + Math.max(0, SERVE_TIMEOUT - this.#serveTimer) * 1_000_000;
        }
        if (this.phase === Phase.RALLY) {
            return now + Math.max(0, RALLY_TIMEOUT - this.#rallyTimer) * 1_000_000;
        }
        return Number.POSITIVE_INFINITY;
    }

    sideForSlot(slot: Slot): number {
        return slot === 0 ? SIDE_PLAYER : SIDE_AI;
    }

    private lastHitter(): Slot | null {
        if (this.lastHitterSlot === 0) {
            return 0;
        }
        if (this.lastHitterSlot === 1) {
            return 1;
        }
        return null;
    }
}

function validHit(data: BallHit): boolean {
    const { position, velocity, spin } = data;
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
