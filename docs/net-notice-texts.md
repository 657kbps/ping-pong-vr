# Net Notice & UI Copy Reference (NetNotice & I18n)

This document specifies the wording, display timing, colors, and localization keys for in-match notices rendered above the net (`HUD/NetNotice`). Implementations live in [scripts/i18n.gd](../scripts/i18n.gd), [scripts/hud.gd](../scripts/hud.gd), [scripts/match_controller.gd](../scripts/match_controller.gd), and [scripts/online/online_match.gd](../scripts/online/online_match.gd). Online matches reuse the exact single-player notice wording, colors, and presentation rules.

## 1. Display Behavior

- **Node & Positioning**: `HUD/NetNotice` defaults to world coordinates `(0, 1.20, 0)`. When a pause or post-match menu is open, `set_notice_above_menu(true)` raises it temporarily to `(0, 2.20, 0)` so the floating menu never obscures the notice; closing the menu restores `(0, 1.20, 0)`.
- **Labels**: Match modes show only the primary notice line; Test Range mode displays both the primary label and live telemetry sub-label.
- **Persistence**: `show_reason(..., duration = 0.0)` creates a persistent notice (pause or final match result) that transient timed notices cannot overwrite.
- **Timing**: Single-player point notices display for `2.15 s` (`POINT_PAUSE`); online point notices follow the relay `POINT` phase (`2.0 s`), and online `LET` notices follow the relay `LET` phase (`1.5 s`). Match results persist until a new match starts.
- **Silent Live States**: Ordinary `WAITING_SERVE` and `RALLY` statuses update `set_status()` for logging/snapshots only and do not pop up over the net.
- **Internationalization**: Active strings follow the system locale (`OS.get_locale()`), matching Simplified Chinese (`zh*`) to `zh` and falling back to English (`en`) for all other locales.

| Color | RGB | Usage |
| --- | --- | --- |
| Green | `(0.30, 0.95, 0.40)` | Point won, match victory |
| Orange | `(1.00, 0.60, 0.18)` | Point-loss reason, match defeat |
| White | `(1.00, 1.00, 1.00)` | Serve retry, LET |
| Warm White | `(1.00, 0.94, 0.79)` | Test Range mode switch toast |
| Beige | `(0.94, 0.88, 0.72)` | Paused |
| Light Blue | `(0.72, 0.92, 1.00)` | Test Range live telemetry |

## 2. Point Won (Player Scores)

| Key | English (`en`) | Chinese (`zh`) | Duration | Trigger |
| --- | --- | --- | --- | --- |
| `notice.point_won` | `Point!` | `得分！` | 2.15 s (SP) / 2.0 s (Online) | Player wins the rally (result only, no reason suffix) |

## 3. Point Lost (Opponent Scores)

Displays the concise fault reason only (no `"Point Lost"` / `"失分"` prefix), in orange for 2.15 s (SP) / 2.0 s (Online).

| Key | English (`en`) | Chinese (`zh`) | Trigger |
| --- | --- | --- | --- |
| `notice.reach_over` | `Reach Over` | `越网击球` | Player contacted the ball over the net |
| `notice.double_hit` | `Double Hit` | `连击` | Two separate strokes by the same player (`new_stroke=true`) |
| `notice.volley` | `Volley` | `未落台击球` | Receiver struck an incoming shot before it bounced |
| `notice.illegal_serve` | `Illegal Serve` | `发球违例` | Serve did not bounce on the server's own side first |
| `notice.serve_fault` | `Serve Fault` | `发球失误` | Serve bounced twice on server's side or hit the net without reaching receiver's court |
| `notice.return_fault` | `Return Fault` | `回球失误` | Return landed on hitter's own side or missed a legal bounce |
| `notice.missed_serve` | `Missed Serve` | `接球失误` | Receiver failed to return a legal serve |
| `notice.double_bounce` | `Double Bounce` | `二次落台` | Incoming ball bounced twice on the receiver's side |
| `notice.out` | `Out` | `回球出界` | Return hit the vertical table side or exited play without landing in |
| `notice.serve_out` | `Serve Out` | `发球出界` | Serve exited play without bouncing legally on receiver's half |

## 4. Serve Retry (`TOSS` Phase)

Displayed in white for 2.0 s via `_retry_serve()`; resets serve without changing the score.

| Key | English (`en`) | Chinese (`zh`) | Trigger |
| --- | --- | --- | --- |
| `notice.serve_missed` | `Serve Missed` | `发球失败` | Ball not struck within 4.2 s of toss |
| `notice.toss_hit_table` | `Toss Hit Table` | `抛球落台` | Tossed ball touched the table before being struck |
| `notice.net_serve` | `Net Serve` | `发球触网` | Unstruck serve touched the net during toss |
| `notice.serve_edge` | `Serve Edge` | `发球碰边` | Unstruck serve clipped the table edge during toss |

## 5. LET & Timeout

Live net touches during flight remain silent until the ball resolves as a legal LET, fault, or rally continuation. LET notices display in white for 1.85 s (SP) / 1.5 s (Online).

| Key | English (`en`) | Chinese (`zh`) | Trigger |
| --- | --- | --- | --- |
| `notice.net_serve` | `Net Serve` | `发球触网` | Serve touched own side, clipped the net, and landed legally (or was obstructed after first bounce) |
| `notice.serve_timeout` | `Serve Timeout` | `发球超时` | Single-player 25 s stall safeguard (replays point without score change) |
| `notice.rally_timeout` | `Rally Timeout` | `回合超时` | Online relay 25 s stall safeguard (replays point without score change) |

## 6. Pause & Match End

| Key | English (`en`) | Chinese (`zh`) | Color | Duration | Trigger |
| --- | --- | --- | --- | --- | --- |
| `notice.paused` | `Paused` | `暂停` | Beige | Persistent until resume/restart | Single-player pause menu opened |
| `notice.match_won` | `Victory` | `比赛获胜` | Green | Persistent until new match | Local player wins the match |
| `notice.match_lost` | `Match Over` | `比赛结束` | Orange | Persistent until new match | Local player loses the match |

## 7. Physics Test Range Mode

Mode transitions display a 1.2 s toast (`lab.drop_30`, `lab.drop_100`, `lab.topspin`, `lab.backspin`, `lab.sidespin`, `lab.feed`, `lab.serve`). Live telemetry refreshes every 0.12 s using `lab.bounce_fmt`, `lab.impact_fmt`, `lab.falling_fmt`, `lab.ball_fmt`, `lab.spin_fmt`, and `lab.mode_hint`.

## 8. Other UI Copy

- **Wall Scoreboard** (`scripts/hud.gd`): `hud.score_line` (`"You %d:%d Opp"` / `"你 %d:%d 对手"`) and `hud.match_score_line` (`"Match %d:%d"` / `"总比分 %d:%d"`), or `hud.test_range` / `hud.physics_lab` in Test Range mode.
- **Serve Prompt** (`scripts/serve_indicator.gd`): `hud.serve_instruction` (`"Press Trigger / Grip to Serve"` / `"按下扳机键 / 侧键发球"`).
- **Menus & Online Notices**: All mode/setup/room/password UI strings are defined in [scripts/i18n.gd](../scripts/i18n.gd) and rendered by [scripts/game_menu.gd](../scripts/game_menu.gd) and [scripts/main.gd](../scripts/main.gd).

## 9. Rule & Terminology References

- [ITTF Handbook (The Laws of Table Tennis)](https://documents.ittf.sport/sites/default/files/public/2022-02/ITTF_HB_2022_clean_v1_0.pdf)
- Notice phrasing uses player-facing court terms (`Serve Fault`, `Return Fault`, `Volley`, `Double Hit`) rather than verbose referee clauses; `Volley` specifically distinguishes striking before the ball bounces from ITTF's body-contact "Obstruction" rule.

Regression coverage: [tests/menu_flow_test.gd](../tests/menu_flow_test.gd) and [tests/physics_test.gd](../tests/physics_test.gd).
