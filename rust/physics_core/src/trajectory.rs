//! Batched trajectory searches. No Godot calls, allocation only for returned samples.
use crate::*;
use serde::{Deserialize, Serialize};
pub const SIM_DT: f64 = 1.0 / 120.0;
const STEP: f64 = 0.001;
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Sample {
    pub position: DVec3,
    pub velocity: DVec3,
    pub spin: DVec3,
    pub time: f64,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Bounce {
    pub position: DVec3,
    pub side: i32,
    pub time: f64,
    pub velocity: DVec3,
}
#[derive(Debug, Clone)]
pub struct Prediction {
    pub valid: bool,
    pub reason: &'static str,
    pub state: Sample,
    pub bounces: Vec<Bounce>,
    pub net_hit: bool,
    pub net_clearance: f64,
    pub side: i32,
}
impl Prediction {
    fn new(position: DVec3, velocity: DVec3, spin: DVec3) -> Self {
        Self {
            valid: false,
            reason: "timeout",
            state: Sample {
                position,
                velocity,
                spin,
                time: 0.0,
            },
            bounces: vec![],
            net_hit: false,
            net_clearance: f64::INFINITY,
            side: 0,
        }
    }
}
#[derive(Debug, Clone)]
pub struct Shot {
    pub valid: bool,
    pub velocity: DVec3,
    pub spin: DVec3,
    pub bounce: DVec3,
    pub score: f64,
}
#[derive(Debug, Clone)]
pub struct Serve {
    pub valid: bool,
    pub velocity: DVec3,
    pub spin: DVec3,
    pub bounces: Vec<Bounce>,
}
#[derive(Debug, Clone)]
pub struct Stroke {
    pub score: f64,
    pub elevation: f64,
    pub yaw: f64,
    pub speed: f64,
    pub front: DVec3,
    pub velocity: DVec3,
}

pub(crate) fn step(
    state: &mut Sample,
    dt: f64,
    p: &PhysicsProfile,
) -> (DVec3, Option<Bounce>, Option<(f64, f64)>) {
    let old = state.clone();
    let (pos, v, s) = integrate_flight(old.position, old.velocity, old.spin, dt, p);
    state.position = pos;
    state.velocity = v;
    state.spin = s;
    state.time += dt;
    let mut net = None;
    if old.position.x * pos.x < 0.0 {
        let at = old
            .position
            .lerp(pos, -old.position.x / (pos.x - old.position.x));
        net = Some((at.y, at.z));
    }
    let mut bounce = None;
    if let Some(impact) =
        crate::ball::sweep_table(old.position, pos).filter(|hit| v.dot(hit.normal) < -0.00001)
    {
        let fraction = impact.fraction;
        let (_, hv, hs) = integrate_flight(old.position, old.velocity, old.spin, dt * fraction, p);
        let hit = impact.point + impact.normal * (BALL_RADIUS + 2.0e-6);
        let (restitution, friction) = table_coefficients(hv.dot(impact.normal).abs(), p);
        let (bv, bs) = if impact.normal.y > 0.99999 {
            table_bounce(hv, hs, p)
        } else {
            crate::ball::passive_contact(hv, hs, impact.normal, restitution, friction)
        };
        let bounce_side = if crate::ball::is_table_top(&impact) {
            side(impact.point.x)
        } else {
            0
        };
        bounce = Some(Bounce {
            position: hit,
            side: bounce_side,
            time: old.time + dt * fraction,
            velocity: bv,
        });
        let (pos, v, s) = integrate_flight(hit, bv, bs, dt * (1.0 - fraction), p);
        state.position = pos;
        state.velocity = v;
        state.spin = s;
    }
    (old.position, bounce, net)
}
fn net_hit(net: Option<(f64, f64)>) -> bool {
    net.is_some_and(|(y, z)| {
        y < NET_TOP + BALL_RADIUS && y > TABLE_TOP - BALL_RADIUS && z.abs() < NET_HALF_WIDTH
    })
}
fn bounded_time(t: f64) -> f64 {
    if t.is_finite() {
        t.clamp(0.0, 10.0)
    } else {
        0.0
    }
}

pub fn evaluate_first_bounce(
    position: DVec3,
    velocity: DVec3,
    spin: DVec3,
    max_time: f64,
    _sim_dt: f64,
    p: &PhysicsProfile,
) -> Prediction {
    let mut r = Prediction::new(position, velocity, spin);
    while r.state.time < bounded_time(max_time) {
        let dt = STEP.min(max_time - r.state.time);
        if dt <= 0.0 {
            break;
        }
        let (_, bounce, net) = step(&mut r.state, dt, p);
        if let Some((y, _)) = net {
            r.net_clearance = y - (NET_TOP + BALL_RADIUS);
        }
        if net_hit(net) {
            r.net_hit = true;
            r.reason = "net";
            return r;
        }
        if let Some(b) = bounce {
            r.valid = b.side != 0;
            r.reason = if r.valid { "" } else { "table_edge" };
            r.side = b.side;
            r.state.position = b.position;
            r.state.time = b.time;
            r.state.velocity = b.velocity;
            r.bounces.push(b);
            return r;
        }
        if r.state.position.y <= BALL_RADIUS && r.state.velocity.y < 0.0 {
            r.reason = "floor";
            return r;
        }
        if r.state.position.x.abs() > 9.0 || r.state.position.z.abs() > 7.5 {
            r.reason = "out";
            return r;
        }
    }
    r
}
pub fn predict_crossing(
    position: DVec3,
    velocity: DVec3,
    spin: DVec3,
    plane_x: f64,
    max_time: f64,
    p: &PhysicsProfile,
) -> Prediction {
    let mut r = Prediction::new(position, velocity, spin);
    if position.x >= plane_x {
        r.reason = "behind_plane";
        return r;
    }
    while r.state.time < bounded_time(max_time) {
        let dt = STEP.min(max_time - r.state.time);
        if dt <= 0.0 {
            break;
        }
        let (previous, bounce, net) = step(&mut r.state, dt, p);
        if net_hit(net) {
            r.reason = "net";
            return r;
        }
        if bounce.is_some() {
            r.reason = "table_bounce";
            return r;
        }
        if previous.x < plane_x && r.state.position.x >= plane_x {
            r.valid = true;
            return r;
        }
        if r.state.position.y <= BALL_RADIUS && r.state.velocity.y < 0.0 {
            r.reason = "floor";
            return r;
        }
        if r.state.position.x.abs() > 8.0 || r.state.position.z.abs() > 6.5 {
            r.reason = "out";
            return r;
        }
    }
    r
}
pub fn predict_intercept(
    position: DVec3,
    velocity: DVec3,
    spin: DVec3,
    plane_x: f64,
    max_time: f64,
    p: &PhysicsProfile,
) -> Prediction {
    let mut r = Prediction::new(position, velocity, spin);
    let mut valid_bounce = false;
    while r.state.time < bounded_time(max_time) {
        let dt = STEP.min(max_time - r.state.time);
        if dt <= 0.0 {
            break;
        }
        let (previous, bounce, net) = step(&mut r.state, dt, p);
        if net_hit(net) {
            r.reason = "net";
            return r;
        }
        if let Some(b) = bounce {
            let side = b.side;
            if side == 0 {
                r.reason = "table_edge";
                return r;
            }
            r.bounces.push(b);
            if r.bounces.len() > 2 {
                r.reason = "double_bounce";
                return r;
            }
            if side == 1 {
                if r.bounces.len() == 1 || (r.bounces.len() == 2 && r.bounces[0].side == -1) {
                    valid_bounce = true;
                } else {
                    r.reason = "double_bounce";
                    return r;
                }
            }
        }
        if r.state.position.y <= BALL_RADIUS && r.state.velocity.y < 0.0 {
            r.reason = "floor";
            return r;
        }
        if valid_bounce
            && r.bounces.last().is_some_and(|b| b.side == 1)
            && previous.x < plane_x
            && r.state.position.x >= plane_x
        {
            let pos = r.state.position;
            if pos.y < 0.45 || pos.y > 2.1 || pos.z.abs() > 1.35 {
                r.reason = "unreachable";
                return r;
            }
            r.valid = true;
            return r;
        }
    }
    r
}
pub fn return_window(
    position: DVec3,
    velocity: DVec3,
    spin: DVec3,
    ai_bounces: i32,
    max_time: f64,
    p: &PhysicsProfile,
) -> Vec<Sample> {
    let mut samples = vec![];
    visit_return_window(position, velocity, spin, ai_bounces, max_time, p, |s| {
        samples.push(s.clone());
    });
    samples
}

/// Streaming AI prediction: no sample vector or Godot dictionaries per decision.
pub fn visit_return_window(
    position: DVec3,
    velocity: DVec3,
    spin: DVec3,
    ai_bounces: i32,
    max_time: f64,
    p: &PhysicsProfile,
    mut visit: impl FnMut(&Sample),
) {
    let mut s = Sample {
        position,
        velocity,
        spin,
        time: 0.0,
    };
    let mut bounces = ai_bounces;
    let mut player_bounced = false;
    let sample_dt = 1.0 / 60.0;
    let mut next_sample = sample_dt;
    while s.time < bounded_time(max_time) {
        let dt = STEP.min(max_time - s.time);
        if dt <= 0.0 {
            break;
        }
        let (previous, bounce, net) = step(&mut s, dt, p);
        if previous.x < 0.0
            && s.position.x >= 0.0
            && net.is_some_and(|(y, z)| y < NET_TOP + BALL_RADIUS && z.abs() < NET_HALF_WIDTH)
        {
            break;
        }
        if let Some(b) = bounce {
            if b.side == 0 {
                break;
            }
            if b.side == -1 {
                if player_bounced || bounces > 0 {
                    break;
                }
                player_bounced = true;
            } else {
                bounces += 1;
                if bounces >= 2 {
                    break;
                }
            }
        }
        if s.position.y < 0.35 || s.position.x > 2.60 || s.position.z.abs() > 1.45 {
            break;
        }
        if s.time + 1e-10 >= next_sample {
            if bounces == 1 {
                visit(&s);
            }
            next_sample += sample_dt;
        }
    }
}
pub fn evaluate_serve(
    position: DVec3,
    velocity: DVec3,
    spin: DVec3,
    p: &PhysicsProfile,
) -> Prediction {
    let mut r = Prediction::new(position, velocity, spin);
    while r.state.time < 4.0 {
        let (_, bounce, net) = step(&mut r.state, STEP, p);
        if net_hit(net) {
            r.net_hit = true;
            r.reason = "net";
            return r;
        }
        if let Some(b) = bounce {
            r.bounces.push(b);
            if r.bounces.len() >= 2 {
                r.valid = r.bounces[0].side == 1
                    && r.bounces[1].side == -1
                    && r.bounces[1].position.z.abs() <= TABLE_HALF_WIDTH * 0.95;
                return r;
            }
        }
        if r.state.position.y <= BALL_RADIUS && r.state.velocity.y < 0.0 {
            r.reason = "floor";
            return r;
        }
        if r.state.position.x.abs() > 8.0 || r.state.position.z.abs() > 6.5 {
            r.reason = "out";
            return r;
        }
    }
    r
}
pub fn find_serve_candidates(origin: DVec3, spin: DVec3, p: &PhysicsProfile) -> Vec<Serve> {
    let mut result = vec![];
    for x in [-4.6, -4.1, -5.1, -3.6, -3.1, -2.6, -2.1, -1.1] {
        for y in [-1.6, -2.4, -0.8, -3.2, -4.0] {
            for z in [-0.55, -0.3, 0.0, 0.3, 0.55] {
                let velocity = DVec3::new(x, y, z);
                let r = evaluate_serve(origin, velocity, spin, p);
                if r.valid {
                    result.push(Serve {
                        valid: true,
                        velocity,
                        spin,
                        bounces: r.bounces,
                    });
                    if result.len() >= 6 {
                        return result;
                    }
                }
            }
        }
    }
    result
}
pub fn find_shot(
    from: DVec3,
    target: DVec3,
    spin: DVec3,
    max_speed: f64,
    p: &PhysicsProfile,
) -> Shot {
    let mut flat = target - from;
    flat.y = 0.0;
    if flat.length() < 0.05 {
        flat = -DVec3::X;
    }
    flat = flat.normalize();
    let mut best = Shot {
        valid: false,
        velocity: flat * 4.6 + DVec3::Y * 4.2,
        spin,
        bounce: DVec3::new(-0.6, TABLE_TOP, 0.0),
        score: 1e20,
    };
    for speed in [5.5, 6.5, 7.5, 8.5, 9.5, 10.5, 12.0, 13.5, 15.0, 17.0, 19.0] {
        if speed > max_speed + 0.75 {
            continue;
        }
        for degrees in [
            -14.0f64, -10.0, -6.0, -2.0, 2.0, 6.0, 10.0, 14.0, 20.0, 28.0, 36.0,
        ] {
            let angle = degrees.to_radians();
            let candidate = flat * (angle.cos() * speed) + DVec3::Y * (angle.sin() * speed);
            let r = evaluate_first_bounce(from, candidate, spin, 2.2, SIM_DT, p);
            if !r.valid || r.side != -1 || r.state.position.z.abs() > TABLE_HALF_WIDTH + 0.02 {
                continue;
            }
            let pos = r.state.position;
            let delta = pos - target;
            let mut score = (delta.x * delta.x + delta.z * delta.z).sqrt()
                + (speed - 8.0f64.clamp(5.5, max_speed.max(5.5))).abs() * 0.035;
            if pos.x > -0.15 {
                score += 1.5;
            }
            if score < best.score {
                best = Shot {
                    valid: true,
                    velocity: candidate,
                    spin,
                    bounce: pos,
                    score,
                };
            }
        }
    }
    best
}
fn candidate_normal(yaw_center: f64, elevation: f64, yaw: f64) -> DVec3 {
    let pitch = elevation.to_radians();
    let yaw = yaw_center + yaw.to_radians();
    DVec3::new(
        -pitch.cos() * yaw.cos(),
        pitch.sin(),
        pitch.cos() * yaw.sin(),
    )
}
fn score_stroke(
    contact: DVec3,
    incoming: DVec3,
    spin: DVec3,
    elevation: f64,
    yaw: f64,
    speed: f64,
    normal: DVec3,
    rubber: &RubberProfile,
    p: &PhysicsProfile,
) -> Stroke {
    let velocity = DVec3::new(-speed, 0.0, 0.0);
    let mut out = Stroke {
        score: f64::INFINITY,
        elevation,
        yaw,
        speed,
        front: normal,
        velocity,
    };
    if (incoming - velocity).dot(normal) >= -0.1 {
        return out;
    }
    let r = rubber_contact_detailed(normal, incoming, spin, velocity, rubber, p);
    if !r.valid {
        return out;
    }
    let landing = evaluate_first_bounce(contact, r.velocity, r.spin, 2.2, 1.0 / 60.0, p);
    if !landing.valid || landing.side != -1 {
        return out;
    }
    let pos = landing.state.position;
    out.score = (pos.x + 0.72).abs() + pos.z.abs() * 0.9 + speed * 0.025;
    if pos.z.abs() > 0.58 || pos.x < -1.15 || pos.x > -0.22 {
        out.score += 1.0;
    }
    if landing.net_clearance < 0.06 {
        out.score += (0.06 - landing.net_clearance) * 20.0;
    }
    out
}
pub fn solve_stroke(
    contact: DVec3,
    incoming: DVec3,
    spin: DVec3,
    rubber: &RubberProfile,
    p: &PhysicsProfile,
) -> Stroke {
    solve_stroke_limited(contact, incoming, spin, rubber, p, 42.0)
}
pub fn solve_stroke_limited(
    contact: DVec3,
    incoming: DVec3,
    spin: DVec3,
    rubber: &RubberProfile,
    p: &PhysicsProfile,
    max_bat_speed: f64,
) -> Stroke {
    let maximum = if max_bat_speed.is_finite() {
        max_bat_speed.clamp(0.0, 42.0)
    } else {
        0.0
    };
    let yaw_center = (-incoming.z).atan2(incoming.x.max(0.5)) * 0.5;
    let mut best = Stroke {
        score: f64::INFINITY,
        elevation: 0.0,
        yaw: 0.0,
        speed: 0.0,
        front: DVec3::new(-1.0, 0.2, 0.0).normalize(),
        velocity: DVec3::new(-0.7f64.min(maximum), 0.0, 0.0),
    };
    for elevation in [-15.0, 0.0, 15.0, 30.0, 45.0] {
        for yaw in [-10.0, 0.0, 10.0] {
            for speed in [0.0f64, 1.0, 2.2, 3.8].map(|s| s.min(maximum)) {
                let r = score_stroke(
                    contact,
                    incoming,
                    spin,
                    elevation,
                    yaw,
                    speed,
                    candidate_normal(yaw_center, elevation, yaw),
                    rubber,
                    p,
                );
                if r.score < best.score {
                    best = r;
                }
            }
        }
    }
    if best.score.is_finite() {
        let base = best.clone();
        for elevation in [base.elevation - 7.5, base.elevation, base.elevation + 7.5] {
            for yaw in [base.yaw - 5.0, base.yaw, base.yaw + 5.0] {
                for speed in [
                    (base.speed - 0.8).max(0.0),
                    base.speed,
                    (base.speed + 0.8).min(4.0).min(maximum),
                ] {
                    let r = score_stroke(
                        contact,
                        incoming,
                        spin,
                        elevation,
                        yaw,
                        speed,
                        candidate_normal(yaw_center, elevation, yaw),
                        rubber,
                        p,
                    );
                    if r.score < best.score {
                        best = r;
                    }
                }
            }
        }
    }
    best
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn flight_step_partition_consistency() {
        let p = PhysicsProfile::default();
        let initial = (DVec3::Y, DVec3::new(8.0, 2.0, 0.0), DVec3::Z * 100.0);
        let all = integrate_flight(initial.0, initial.1, initial.2, 0.1, &p);
        let mut split = initial;
        for _ in 0..100 {
            split = integrate_flight(split.0, split.1, split.2, 0.001, &p);
        }
        assert!((all.0 - split.0).length() < 1e-12);
        assert!((all.1 - split.1).length() < 1e-12);
    }
    #[test]
    fn serve_search_has_legal_candidates() {
        let p = PhysicsProfile::default();
        let candidates = find_serve_candidates(DVec3::new(1.52, 1.08, 0.0), DVec3::ZERO, &p);
        assert!(!candidates.is_empty());
        assert!(candidates
            .iter()
            .all(|c| c.bounces[0].side == 1 && c.bounces[1].side == -1));
    }
    #[test]
    fn limited_stroke_never_exceeds_available_bat_speed() {
        let p = PhysicsProfile::default();
        let rubber = RubberProfile::default();
        for maximum in [0.0, 1.0, 2.6] {
            let stroke = solve_stroke_limited(
                DVec3::new(1.25, 1.1, 0.0),
                DVec3::new(5.0, -1.0, 0.0),
                DVec3::ZERO,
                &rubber,
                &p,
                maximum,
            );
            assert!(stroke.velocity.length() <= maximum + 1e-12);
            assert!(stroke.speed <= maximum + 1e-12);
        }
    }
    #[test]
    fn stroke_landing_matches_live_kernel() {
        use crate::ball::{BallKernel, BallState};
        let p = PhysicsProfile::default();
        let rubber = RubberProfile::default();
        let position = DVec3::new(1.25, 1.1, 0.0);
        let incoming = DVec3::new(5.0, -1.0, 0.0);
        let stroke = solve_stroke(position, incoming, DVec3::ZERO, &rubber, &p);
        assert!(stroke.score.is_finite());
        let (velocity, spin) = rubber_contact(
            stroke.front,
            incoming,
            DVec3::ZERO,
            stroke.velocity,
            &rubber,
            &p,
        );
        let predicted = evaluate_first_bounce(position, velocity, spin, 2.2, SIM_DT, &p);
        assert!(predicted.valid);
        let mut state = BallState {
            position,
            velocity,
            spin,
        };
        let mut kernel = BallKernel::default();
        let mut found = false;
        for _ in 0..2200 {
            let events = kernel.step(&mut state, STEP, 1.0, &p, &[], |_, _, _| None);
            if let Some(event) = events.iter().find(|e| e.kind == "table") {
                let center = event.position + event.normal * (BALL_RADIUS + 2e-6);
                assert!(
                    (predicted.state.position - center).length() < 1e-8,
                    "predicted {:?} live {:?}",
                    predicted.state.position,
                    center
                );
                assert!((predicted.state.time - event.time).abs() < 1e-8);
                found = true;
                break;
            }
        }
        assert!(found);
    }
    #[test]
    fn crossing_stops_at_second_bounce() {
        let p = PhysicsProfile::default();
        let r = predict_crossing(
            DVec3::new(0.3, 0.8, 0.0),
            DVec3::new(1.0, -2.0, 0.0),
            DVec3::ZERO,
            1.4,
            1.5,
            &p,
        );
        assert!(!r.valid);
        assert_eq!(r.reason, "table_bounce");
    }
}
