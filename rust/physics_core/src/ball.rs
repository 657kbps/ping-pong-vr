//! Dedicated ball flight and continuous contacts. Godot nodes never enter this module.
use crate::{
    air_acceleration, rubber_contact_detailed, table_bounce, PhysicsProfile, RubberProfile,
    BALL_MAX_SPIN,
};
use glam::{DQuat, DVec3};

pub const RADIUS: f64 = 0.02;
pub const FIXED_DT: f64 = 0.001;
const PHYSICAL_RELEASE_GAP: f64 = 0.002;
// Scoring uses clear separation from the whole bat, independently of CCD.
// A late-backswing-to-forward transition can open a ~7-12 cm gap before the
// accelerating bat overtakes the receding ball on the same swing.
const STROKE_RELEASE_GAP: f64 = 0.14;
const STROKE_OVERTAKE_WINDOW: f64 = 0.14;
const EPS: f64 = 1.0e-7;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct BallState {
    pub position: DVec3,
    pub velocity: DVec3,
    pub spin: DVec3,
}
#[derive(Clone, Debug)]
pub struct PaddleMotion {
    pub id: u64,
    pub origin: DVec3,
    pub rotation: DQuat,
    pub end_origin: DVec3,
    pub end_rotation: DQuat,
    pub velocity: DVec3,
    pub angular_velocity: DVec3,
    pub center_of_mass: DVec3,
    pub front: RubberProfile,
    pub back: RubberProfile,
    pub enabled: bool,
}
impl PaddleMotion {
    /// Geometry moves during a tick. The lever arm must use the COM at the
    /// contact pose, never its tick-start position; otherwise translation
    /// spuriously becomes angular impact velocity.
    fn point_velocity(&self, point: DVec3, fraction: f64) -> DVec3 {
        let local_com = self.rotation.conjugate() * (self.center_of_mass - self.origin);
        let rotation = self.rotation.slerp(self.end_rotation, fraction);
        let com = self.origin.lerp(self.end_origin, fraction) + rotation * local_com;
        self.velocity + self.angular_velocity.cross(point - com)
    }
}

#[derive(Clone, Debug)]
pub struct Contact {
    pub kind: &'static str,
    pub paddle_id: u64,
    pub position: DVec3,
    pub normal: DVec3,
    pub time: f64,
    pub incoming: BallState,
    pub outgoing: BallState,
    pub paddle_velocity: DVec3,
    pub rubber: bool,
    /// Separate scoring contacts only after the ball clearly leaves the stroke.
    /// Physical recontacts still resolve after the much smaller CCD release gap.
    pub new_stroke: bool,
}
#[derive(Clone, Copy)]
pub struct Hit {
    pub fraction: f64,
    pub point: DVec3,
    pub normal: DVec3,
}

/// Closest point and signed distance to an oriented box (no inflated AABB corner hits).
fn box_distance(p: DVec3, half: DVec3) -> (f64, DVec3, DVec3) {
    let q = p.clamp(-half, half);
    let delta = p - q;
    let length = delta.length();
    if length > EPS {
        return (length, q, delta / length);
    }
    let gap = half - p.abs();
    let axis = if gap.x <= gap.y && gap.x <= gap.z {
        0
    } else if gap.y <= gap.z {
        1
    } else {
        2
    };
    let mut n = DVec3::ZERO;
    n[axis] = if p[axis] >= 0.0 { 1.0 } else { -1.0 };
    let point = p + n * gap[axis];
    (-gap[axis], point, n)
}
fn cylinder_distance(p: DVec3, radius: f64, half_depth: f64) -> (f64, DVec3, DVec3) {
    let radial = DVec3::new(p.x, p.y, 0.0);
    let r = radial.length();
    let unit = if r > EPS { radial / r } else { DVec3::X };
    let q = unit * r.min(radius) + DVec3::Z * p.z.clamp(-half_depth, half_depth);
    let delta = p - q;
    let length = delta.length();
    if length > EPS {
        return (length, q, delta / length);
    }
    let edge = radius - r;
    let face = half_depth - p.z.abs();
    let n = if face <= edge {
        DVec3::Z * if p.z >= 0.0 { 1.0 } else { -1.0 }
    } else {
        unit
    };
    let d = face.min(edge);
    (-d, p + n * d, n)
}

/// Conservative advancement uses a Lipschitz bound on relative surface motion.
/// This catches high-speed sweeps, rotating bats, rounded table rims and initial overlap.
pub fn sweep_distance<F>(
    start: DVec3,
    end: DVec3,
    surface_travel: f64,
    mut distance: F,
) -> Option<Hit>
where
    F: FnMut(DVec3, f64) -> (f64, DVec3, DVec3),
{
    let travel = (end - start).length() + surface_travel;
    let mut t = 0.0;
    for _ in 0..160 {
        let center = start.lerp(end, t);
        let (d, point, normal) = distance(center, t);
        if d <= RADIUS + EPS {
            return Some(Hit {
                fraction: t,
                point,
                normal,
            });
        }
        if travel <= EPS {
            return None;
        }
        t += ((d - RADIUS) / travel * 0.9).max(1.0e-8);
        if t > 1.0 {
            return None;
        }
    }
    None
}
pub fn sweep_table(start: DVec3, end: DVec3) -> Option<Hit> {
    let center = DVec3::new(0.0, 0.735, 0.0);
    sweep_distance(start, end, 0.0, |p, _| {
        let (d, q, n) = box_distance(p - center, DVec3::new(1.37, 0.025, 0.7625));
        (d, q + center, n)
    })
}
pub fn is_table_top(hit: &Hit) -> bool {
    hit.normal.y > 0.0001
        && (hit.point.y - 0.76).abs() <= 0.001
        && hit.point.x.abs() <= 1.371
        && hit.point.z.abs() <= 0.7635
}
fn sweep_paddle(
    start: DVec3,
    end: DVec3,
    p: &PaddleMotion,
    a: f64,
    b: f64,
    handle: bool,
) -> Option<Hit> {
    let angle = p.rotation.angle_between(p.end_rotation).abs();
    let surface_travel = (p.end_origin - p.origin).length() * (b - a) + angle * 0.26 * (b - a);
    sweep_distance(start, end, surface_travel, |point, t| {
        let fraction = a + (b - a) * t;
        let origin = p.origin.lerp(p.end_origin, fraction);
        let rotation = p.rotation.slerp(p.end_rotation, fraction);
        let local = rotation.conjugate() * (point - origin);
        let (d, q, n) = if handle {
            box_distance(local - DVec3::Y * 0.04, DVec3::new(0.0155, 0.04, 0.009))
        } else {
            cylinder_distance(local - DVec3::Y * 0.165, 0.079, 0.006)
        };
        let offset = DVec3::Y * if handle { 0.04 } else { 0.165 };
        (d, origin + rotation * (q + offset), rotation * n)
    })
}

pub fn passive_contact(
    v: DVec3,
    w: DVec3,
    n: DVec3,
    restitution: f64,
    friction: f64,
) -> (DVec3, DVec3) {
    let normal_speed = v.dot(n);
    if normal_speed >= 0.0 {
        return (v, w);
    }
    let slip = v - n * normal_speed + w.cross(-n * RADIUS);
    let dv = if slip.length() > EPS {
        -slip.normalize()
            * (slip.length() * 0.4).min(friction * (1.0 + restitution) * -normal_speed)
    } else {
        DVec3::ZERO
    };
    (
        (v - n * ((1.0 + restitution) * normal_speed) + dv).clamp_length_max(42.0),
        (w - n.cross(dv) * (1.5 / RADIUS)).clamp_length_max(BALL_MAX_SPIN),
    )
}

#[derive(Clone, Debug, Default)]
pub struct PaddleDiagnostics {
    pub paddle_id: u64,
    pub episode_at_start: bool,
    pub cooldown_at_start: f64,
    pub episode_skips: usize,
    pub cooldown_skips: usize,
    pub sweeps: usize,
    pub blade_candidates: usize,
    pub handle_candidates: usize,
    pub separating_candidates: usize,
}

/// Owns deterministic simulation time and contact latches across coarse Godot ticks.
#[derive(Default)]
pub struct BallKernel {
    pub time: f64,
    /// Optional per-tick counters; default-off and storage is reused.
    pub capture_collisions: bool,
    pub collision_diagnostics: Vec<PaddleDiagnostics>,
    episodes: std::collections::BTreeSet<u64>,
    stroke_paddle: Option<u64>,
    last_stroke_paddle: Option<u64>,
    last_stroke_normal: DVec3,
    last_stroke_time: f64,
}
impl BallKernel {
    pub fn reset(&mut self) {
        let capture_collisions = self.capture_collisions;
        *self = Self::default();
        self.capture_collisions = capture_collisions;
    }
    pub fn step<'a, F>(
        &mut self,
        state: &mut BallState,
        dt: f64,
        gravity_scale: f64,
        profile: &PhysicsProfile,
        paddles: &'a [PaddleMotion],
        mut net: F,
    ) -> Vec<Contact>
    where
        F: FnMut(DVec3, &mut BallState, f64) -> Option<Contact>,
    {
        let mut events = Vec::new();
        self.collision_diagnostics.clear();
        if self.capture_collisions {
            self.collision_diagnostics
                .extend(paddles.iter().map(|p| PaddleDiagnostics {
                    paddle_id: p.id,
                    episode_at_start: self.episodes.contains(&p.id),
                    // Kept in capture schema for older log analyzers. Physical
                    // contacts re-arm on geometric separation, never a timer.
                    cooldown_at_start: 0.0,
                    ..PaddleDiagnostics::default()
                }));
        }
        if !dt.is_finite()
            || dt <= 0.0
            || dt > 0.1
            || !state.position.is_finite()
            || !state.velocity.is_finite()
            || !state.spin.is_finite()
        {
            return events;
        }
        let mut elapsed = 0.0;
        while elapsed < dt - EPS {
            let h = FIXED_DT.min(dt - elapsed);
            let mut remaining = h;
            let mut local = 0.0;
            for _ in 0..8 {
                if remaining <= 1.0e-8 {
                    break;
                }
                let before = *state;
                let acc = air_acceleration(state.velocity, state.spin, profile)
                    + DVec3::Y * 9.80665 * (1.0 - gravity_scale);
                let predicted_v = (state.velocity + acc * remaining).clamp_length_max(42.0);
                let predicted_w = state.spin * (-profile.spin_decay * remaining).exp();
                let end = state.position + predicted_v * remaining;
                let mut best: Option<(Hit, &str, Option<&PaddleMotion>, bool)> = None;
                let mut consider = |hit: Option<Hit>,
                                    kind: &'static str,
                                    p: Option<&'a PaddleMotion>,
                                    rubber: bool| {
                    if let Some(hit) = hit {
                        let relative = predicted_v
                            - p.map(|p| {
                                p.point_velocity(
                                    hit.point,
                                    (elapsed + local + remaining * hit.fraction) / dt,
                                )
                            })
                            .unwrap_or(DVec3::ZERO);
                        if relative.dot(hit.normal) < -0.00001
                            && best.as_ref().is_none_or(|x| hit.fraction < x.0.fraction)
                        {
                            best = Some((hit, kind, p, rubber));
                        }
                    }
                };
                consider(sweep_table(state.position, end), "table", None, false);
                if end.y <= RADIUS && predicted_v.y < 0.0 && end.x.abs() < 6.0 && end.z.abs() < 5.0
                {
                    let t =
                        ((state.position.y - RADIUS) / (state.position.y - end.y)).clamp(0.0, 1.0);
                    let mut point = state.position.lerp(end, t) - DVec3::Y * RADIUS;
                    point.y = 0.0;
                    consider(
                        Some(Hit {
                            fraction: t,
                            point,
                            normal: DVec3::Y,
                        }),
                        "floor",
                        None,
                        false,
                    );
                }
                // Rigid chrome posts: same finite cylinders as RoomBuilder.
                for z in [-0.9, 0.9] {
                    let origin = DVec3::new(0.0, 0.844, z);
                    consider(
                        sweep_distance(state.position, end, 0.0, |p, _| {
                            let local = p - origin;
                            let (d, q, n) = cylinder_distance(
                                DVec3::new(local.x, local.z, local.y),
                                0.016,
                                0.0975,
                            );
                            (
                                d,
                                origin + DVec3::new(q.x, q.z, q.y),
                                DVec3::new(n.x, n.z, n.y),
                            )
                        }),
                        "net_post",
                        None,
                        false,
                    );
                }
                for (paddle_index, p) in paddles.iter().enumerate().filter(|(_, p)| p.enabled) {
                    let fraction = (elapsed + local) / dt;
                    let end_fraction = (elapsed + local + remaining) / dt;
                    // A 2 mm gap rearms physical response; a clear 6 cm gap
                    // ends the scoring stroke. A rolling/grazing follow-through
                    // may produce several real impulses without being a double hit.
                    if self.episodes.contains(&p.id) || self.stroke_paddle == Some(p.id) {
                        let rot = p.rotation.slerp(p.end_rotation, fraction);
                        let q = rot.conjugate()
                            * (state.position - p.origin.lerp(p.end_origin, fraction));
                        let gap = cylinder_distance(q - DVec3::Y * 0.165, 0.079, 0.006).0
                            .min(box_distance(q - DVec3::Y * 0.04, DVec3::new(0.0155, 0.04, 0.009)).0)
                            - RADIUS;
                        if gap > PHYSICAL_RELEASE_GAP { self.episodes.remove(&p.id); }
                        if gap > STROKE_RELEASE_GAP && self.stroke_paddle == Some(p.id) {
                            self.stroke_paddle = None;
                        }
                    }
                    if self.episodes.contains(&p.id) {
                        if let Some(stats) = self.collision_diagnostics.get_mut(paddle_index) {
                            stats.episode_skips += 1;
                        }
                        continue;
                    }
                    let hit = sweep_paddle(state.position, end, p, fraction, end_fraction, false);
                    let handle_hit =
                        sweep_paddle(state.position, end, p, fraction, end_fraction, true);
                    if let Some(stats) = self.collision_diagnostics.get_mut(paddle_index) {
                        stats.sweeps += 1;
                        stats.blade_candidates += usize::from(hit.is_some());
                        stats.handle_candidates += usize::from(handle_hit.is_some());
                        for candidate in [hit.as_ref(), handle_hit.as_ref()].into_iter().flatten() {
                            let point_velocity = p.point_velocity(
                                candidate.point,
                                fraction + (end_fraction - fraction) * candidate.fraction,
                            );
                            if (predicted_v - point_velocity).dot(candidate.normal) >= -0.00001 {
                                stats.separating_candidates += 1;
                            }
                        }
                    }
                    let rubber = hit.as_ref().is_some_and(|hit| {
                        let rot = p.rotation.slerp(
                            p.end_rotation,
                            fraction + (end_fraction - fraction) * hit.fraction,
                        );
                        hit.normal.dot(rot * DVec3::Z).abs() > 0.80
                    });
                    consider(hit, "paddle", Some(p), rubber);
                    consider(handle_hit, "paddle", Some(p), false);
                }
                let used = best
                    .as_ref()
                    .map(|x| remaining * x.0.fraction)
                    .unwrap_or(remaining);
                state.velocity = (before.velocity + acc * used).clamp_length_max(42.0);
                state.spin = before.spin * (-profile.spin_decay * used).exp();
                state.position = before.position + state.velocity * used;
                // Soft cloth participates before a later rigid TOI and mutates the same net state.
                if let Some(mut event) =
                    net(before.position, state, self.time + elapsed + local + used)
                {
                    event.time = self.time + elapsed + local + used;
                    self.stroke_paddle = None;
                    self.last_stroke_paddle = None;
                    events.push(event);
                }
                if let Some((hit, kind, p, rubber)) = best {
                    // A cloth collision before the rigid contact invalidates its predicted path.
                    if (state.position - (before.position + state.velocity * used)).length() > 0.002
                        && kind != "floor"
                    {
                        remaining = 0.0;
                        continue;
                    }
                    let incoming = *state;
                    state.position = hit.point + hit.normal * (RADIUS + 2.0e-6);
                    let paddle_velocity = p
                        .map(|p| p.point_velocity(hit.point, (elapsed + local + used) / dt))
                        .unwrap_or(DVec3::ZERO);
                    let v = state.velocity - paddle_velocity;
                    if rubber {
                        let p = p.unwrap();
                        let fraction = (elapsed + local + used) / dt;
                        let front = p.rotation.slerp(p.end_rotation, fraction) * DVec3::Z;
                        let r = if hit.normal.dot(front) >= 0.0 {
                            &p.front
                        } else {
                            &p.back
                        };
                        let response = rubber_contact_detailed(
                            hit.normal,
                            state.velocity,
                            state.spin,
                            paddle_velocity,
                            r,
                            profile,
                        );
                        state.velocity = response.velocity;
                        state.spin = response.spin;
                    } else if kind == "table" && hit.normal.y > 0.99999 {
                        (state.velocity, state.spin) =
                            table_bounce(state.velocity, state.spin, profile);
                    } else {
                        let (e, mu) = match kind {
                            "table" => crate::table_coefficients(v.dot(hit.normal).abs(), profile),
                            "floor" => (0.55, 0.40),
                            "net_post" => (0.20, 0.65),
                            _ => (0.65, 0.4),
                        };
                        let (v, w) = passive_contact(v, state.spin, hit.normal, e, mu);
                        state.velocity = v + paddle_velocity;
                        state.spin = w;
                        if kind == "floor" && state.velocity.y < 0.10 {
                            state.velocity.y = 0.0;
                        }
                    }
                    let kind = if kind == "table" && !is_table_top(&hit) {
                        "table_edge"
                    } else {
                        kind
                    };
                    let contact_time = self.time + elapsed + local + used;
                    let new_stroke = if let Some(p) = p {
                        let same_overtake = self.last_stroke_paddle == Some(p.id)
                            && contact_time - self.last_stroke_time <= STROKE_OVERTAKE_WINDOW
                            && hit.normal.dot(self.last_stroke_normal) > 0.5
                            && incoming.velocity.dot(hit.normal) > 0.25;
                        let starts_stroke = self.stroke_paddle != Some(p.id) && !same_overtake;
                        self.stroke_paddle = Some(p.id);
                        self.last_stroke_paddle = Some(p.id);
                        if starts_stroke {
                            self.last_stroke_time = contact_time;
                        }
                        self.last_stroke_normal = hit.normal;
                        self.episodes.insert(p.id);
                        starts_stroke
                    } else {
                        self.stroke_paddle = None;
                        self.last_stroke_paddle = None;
                        false
                    };
                    events.push(Contact {
                        kind,
                        paddle_id: p.map_or(0, |p| p.id),
                        position: hit.point,
                        normal: hit.normal,
                        time: contact_time,
                        incoming,
                        outgoing: *state,
                        paddle_velocity,
                        rubber,
                        new_stroke,
                    });
                    let consumed = used.max(1.0e-7);
                    if kind == "floor" && state.velocity.y == 0.0 {
                        // Resting support consumes this substep once. Repeated
                        // zero-time impacts otherwise create a contact storm.
                        remaining = 0.0;
                    } else {
                        remaining -= consumed;
                    }
                    local += consumed;
                } else {
                    remaining = 0.0;
                }
                let _ = predicted_w;
            }
            elapsed += h;
        }
        self.time += dt;
        events
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn swept_table_edges_are_round() {
        let hit = sweep_table(
            DVec3::new(-0.7, 0.85, 0.7805),
            DVec3::new(-0.7, 0.74, 0.7805),
        )
        .unwrap();
        assert!(is_table_top(&hit));
        assert!(hit.normal.y > 0.0 && hit.normal.y < 0.6);
        assert!(sweep_table(DVec3::new(-0.7, 0.85, 0.80), DVec3::new(-0.7, 0.74, 0.80)).is_none());
    }
    #[test]
    fn side_and_underside_are_not_legal() {
        for (a, b) in [
            (DVec3::new(-0.7, 0.758, 0.83), DVec3::new(-0.7, 0.758, 0.76)),
            (DVec3::new(-0.7, 0.65, 0.3), DVec3::new(-0.7, 0.73, 0.3)),
        ] {
            assert!(!is_table_top(&sweep_table(a, b).unwrap()));
        }
    }
    #[test]
    fn high_speed_table_does_not_tunnel_and_replays() {
        let mut a = BallState {
            position: DVec3::new(0.7, 0.9, 0.3),
            velocity: DVec3::new(0.0, -42.0, 0.0),
            spin: DVec3::ZERO,
        };
        let mut b = a;
        let mut ka = BallKernel::default();
        let mut kb = BallKernel::default();
        let ea = ka.step(
            &mut a,
            1.0 / 180.0,
            1.0,
            &PhysicsProfile::default(),
            &[],
            |_, _, _| None,
        );
        let eb = kb.step(
            &mut b,
            1.0 / 180.0,
            1.0,
            &PhysicsProfile::default(),
            &[],
            |_, _, _| None,
        );
        assert_eq!(a, b);
        assert_eq!(ea.len(), eb.len());
        assert_eq!(ea[0].kind, "table");
        assert!(a.velocity.y > 0.0);
    }
    #[test]
    fn moving_rotating_bat_uses_center_of_mass_at_contact_time() {
        let dt = 1.0 / 90.0;
        let velocity = DVec3::X * 10.0;
        let angular_velocity = DVec3::Y * 25.0;
        let origin = DVec3::new(2.0, 1.0, 0.0);
        let center_of_mass = origin + DVec3::Y * 0.165;
        let paddle = PaddleMotion {
            id: 1,
            origin,
            rotation: DQuat::IDENTITY,
            end_origin: origin + velocity * dt,
            end_rotation: DQuat::from_rotation_y(angular_velocity.y * dt),
            velocity,
            angular_velocity,
            center_of_mass,
            front: RubberProfile::default(),
            back: RubberProfile::default(),
            enabled: true,
        };
        let mut state = BallState {
            position: origin + DVec3::new(0.0, 0.165, 0.05),
            velocity: velocity - DVec3::Z * 4.0,
            spin: DVec3::ZERO,
        };
        let events = BallKernel::default().step(
            &mut state,
            dt,
            0.0,
            &PhysicsProfile::default(),
            &[paddle],
            |_, _, _| None,
        );
        let contact = events
            .iter()
            .find(|event| event.kind == "paddle")
            .expect("face contact");
        let com_at_contact = center_of_mass + velocity * contact.time;
        let expected = velocity + angular_velocity.cross(contact.position - com_at_contact);
        assert!(
            (contact.paddle_velocity - expected).length() < 1.0e-9,
            "impact velocity {:?} must use moving COM {:?}, expected {:?}",
            contact.paddle_velocity,
            com_at_contact,
            expected
        );
    }

    #[test]
    fn translating_wrist_swing_does_not_reject_a_real_slow_face_hit() {
        let dt = 1.0 / 90.0;
        let origin = DVec3::new(2.0, 1.0, 0.0);
        let paddle = PaddleMotion {
            id: 7,
            origin,
            rotation: DQuat::IDENTITY,
            end_origin: origin + DVec3::X * 10.0 * dt,
            end_rotation: DQuat::from_rotation_y(25.0 * dt),
            velocity: DVec3::X * 10.0,
            angular_velocity: DVec3::Y * 25.0,
            center_of_mass: origin + DVec3::Y * 0.165,
            front: RubberProfile::default(),
            back: RubberProfile::default(),
            enabled: true,
        };
        let initial = BallState {
            position: origin + DVec3::new(0.0, 0.165, 0.029),
            velocity: DVec3::new(10.0, 0.0, -0.5),
            spin: DVec3::ZERO,
        };
        let mut state = initial;
        let mut kernel = BallKernel::default();
        kernel.capture_collisions = true;
        let events = kernel.step(
            &mut state,
            dt,
            0.0,
            &PhysicsProfile::default(),
            std::slice::from_ref(&paddle),
            |_, _, _| None,
        );
        let contact = events
            .iter()
            .find(|e| e.kind == "paddle")
            .expect("slow face hit must not tunnel");
        let old_point_velocity = paddle.velocity
            + paddle
                .angular_velocity
                .cross(contact.position - paddle.center_of_mass);
        assert!(
            (contact.incoming.velocity - old_point_velocity).dot(contact.normal) > 0.0,
            "the tick-start COM incorrectly classified this real hit as separating"
        );
        assert!((contact.incoming.velocity - contact.paddle_velocity).dot(contact.normal) < -0.05);
        assert!(kernel.collision_diagnostics[0].blade_candidates > 0);
        let mut without_capture = initial;
        let plain_events = BallKernel::default().step(
            &mut without_capture,
            dt,
            0.0,
            &PhysicsProfile::default(),
            std::slice::from_ref(&paddle),
            |_, _, _| None,
        );
        assert_eq!(state, without_capture, "capture must not change simulation");
        assert_eq!(events.len(), plain_events.len());
        state.position = origin + DVec3::Z * 0.3;
        kernel.step(
            &mut state,
            dt,
            0.0,
            &PhysicsProfile::default(),
            std::slice::from_ref(&paddle),
            |_, _, _| None,
        );
        assert_eq!(kernel.collision_diagnostics[0].cooldown_skips, 0);
        assert_eq!(kernel.collision_diagnostics[0].cooldown_at_start, 0.0);
        let mut stationary = paddle.clone();
        stationary.end_origin = stationary.origin;
        stationary.end_rotation = stationary.rotation;
        stationary.velocity = DVec3::ZERO;
        stationary.angular_velocity = DVec3::ZERO;
        state.position = origin + stationary.rotation * DVec3::new(0.0, 0.165, 0.04);
        state.velocity = stationary.rotation * DVec3::new(0.0, 0.0, -4.0);
        state.spin = DVec3::ZERO;
        let recontact = kernel.step(&mut state, dt, 0.0, &PhysicsProfile::default(),
            std::slice::from_ref(&stationary), |_, _, _| None);
        assert!(kernel.time < 0.15);
        assert_eq!(recontact.iter().filter(|e| e.kind == "paddle").count(), 1,
            "a physically separated ball must hit the same paddle again without a 150 ms ghost window");
        assert!(recontact.iter().find(|e| e.kind == "paddle").unwrap().new_stroke,
            "geometrically separated rapid second hit must also reach scoring");
    }

    #[test]
    fn floor_settles_without_event_storm() {
        let mut s = BallState {
            position: DVec3::new(3.0, 0.025, 0.0),
            velocity: DVec3::new(0.0, -0.12, 0.0),
            spin: DVec3::ZERO,
        };
        let mut k = BallKernel::default();
        let mut audible = 0;
        for _ in 0..360 {
            for e in k.step(
                &mut s,
                1.0 / 180.0,
                1.0,
                &PhysicsProfile::default(),
                &[],
                |_, _, _| None,
            ) {
                if e.incoming.velocity.y.abs() > 0.20 {
                    audible += 1;
                }
            }
        }
        assert!(audible <= 1);
        assert!((s.position.y - RADIUS).abs() < 0.001);
    }

    #[test]
    fn accelerating_single_swing_overtake_stays_one_stroke() {
        let dt = 1.0 / 180.0;
        let p = PhysicsProfile::default();
        let mut kernel = BallKernel::default();
        let make_paddle = |z: f64, vz: f64| PaddleMotion {
            id: 42,
            origin: DVec3::new(0.0, 1.0 - 0.165, z),
            rotation: DQuat::IDENTITY,
            end_origin: DVec3::new(0.0, 1.0 - 0.165, z + vz * dt),
            end_rotation: DQuat::IDENTITY,
            velocity: DVec3::new(0.0, 0.0, vz),
            angular_velocity: DVec3::ZERO,
            center_of_mass: DVec3::new(0.0, 1.0, z),
            front: RubberProfile::default(),
            back: RubberProfile::default(),
            enabled: true,
        };
        let mut s = BallState {
            position: DVec3::new(0.0, 1.0, 0.032),
            velocity: DVec3::new(0.0, 0.0, -2.0),
            spin: DVec3::ZERO,
        };
        let first = kernel.step(&mut s, dt, 0.0, &p, &[make_paddle(0.0, -0.2)], |_, _, _| None);
        assert_eq!(first.len(), 1);
        assert!(first[0].new_stroke);
        // Open > STROKE_RELEASE_GAP while ball still recedes (+Z) and paddle accelerates behind it.
        s.position = DVec3::new(0.0, 1.0, 0.20);
        s.velocity = DVec3::new(0.0, 0.0, 1.3);
        let _ = kernel.step(&mut s, dt, 0.0, &p, &[make_paddle(0.0, 0.5)], |_, _, _| None);
        s.position = DVec3::new(0.0, 1.0, 0.21);
        s.velocity = DVec3::new(0.0, 0.0, 1.3);
        let second = kernel.step(&mut s, dt, 0.0, &p, &[make_paddle(0.18, 6.0)], |_, _, _| None);
        assert_eq!(second.len(), 1, "physical catch-up impulse must still occur");
        assert!(!second[0].new_stroke, "same-swing catch-up on a receding ball must not fault double-hit");
    }
}
