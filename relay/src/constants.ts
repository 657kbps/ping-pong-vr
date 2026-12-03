/**
 * Gameplay constants mirrored from scripts/game_constants.gd. The relay never
 * simulates the ball; it only sanity-checks the values clients report, so any
 * change here must stay in lockstep with the client.
 */

export const SIDE_PLAYER = -1;
export const SIDE_AI = 1;
export const BALL_MAX_SPEED = 42.0;
export const BALL_MAX_SPIN = 900.0;
export const ROOM_HALF_X = 8.0;
export const ROOM_HALF_Z = 6.5;
