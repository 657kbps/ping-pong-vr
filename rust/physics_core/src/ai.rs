//! Allocation-free interception and physical stroke planning for the six AI tiers.
//! The planner chooses bat motion; only the live ball kernel applies impulses.
use crate::{trajectory::{self, Sample}, *};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(i32)]
pub enum Technique { Block, Drive, Push, Topspin, Sidespin, Banana, Counter, Smash, Drop, Lob, Feed }
impl Technique {
    pub fn from_id(id: i32) -> Self {
        match id { 1 => Self::Drive, 2 => Self::Push, 3 => Self::Topspin,
            4 => Self::Sidespin, 5 => Self::Banana, 6 => Self::Counter,
            7 => Self::Smash, 8 => Self::Drop, 9 => Self::Lob, 10 => Self::Feed, _ => Self::Block }
    }
    fn brush(self, amount: f64, direction: f64) -> DVec3 {
        match self {
            Self::Push => DVec3::new(0.0, -amount, 0.0),
            Self::Topspin | Self::Counter | Self::Lob => DVec3::new(0.0, amount, 0.0),
            Self::Sidespin => DVec3::new(0.0, amount * 0.25, amount * direction),
            Self::Banana => DVec3::new(0.0, amount * 0.8, amount * direction * 0.6),
            Self::Drop => DVec3::new(amount * 0.35, -amount * 0.25, 0.0),
            _ => DVec3::ZERO,
        }
    }
}

/// Continuous style objectives; these never bypass collision or table legality.
#[derive(Debug, Clone, Copy)]
pub struct ShotStyle {
    pub clearance: f64,
    pub pace: f64,
    pub spin: f64,
}
impl Default for ShotStyle {
    fn default() -> Self { Self { clearance: 0.0, pace: 1.0, spin: 1.0 } }
}

#[derive(Debug, Clone)]
pub struct StrokePlan {
    pub valid: bool,
    pub front: DVec3,
    pub velocity: DVec3,
    pub outgoing: DVec3,
    pub spin: DVec3,
    pub landing: DVec3,
    pub clearance: f64,
    pub score: f64,
    pub technique: Technique,
    pub local_evaluations: u32,
    pitch: f64,
    yaw: f64,
    drive: f64,
    brush: f64,
}
impl Default for StrokePlan {
    fn default() -> Self {
        Self { valid: false, front: DVec3::new(-1.0, 0.2, 0.0).normalize(),
            velocity: DVec3::ZERO, outgoing: DVec3::ZERO, spin: DVec3::ZERO,
            landing: DVec3::ZERO, clearance: 0.0, score: f64::INFINITY,
            technique: Technique::Block, local_evaluations: 0, pitch: 0.0, yaw: 0.0, drive: 0.0, brush: 0.0 }
    }
}

/// Match the 1 ms live integration, without Prediction's bounce Vec per candidate.
fn landing(position: DVec3, velocity: DVec3, spin: DVec3, p: &PhysicsProfile) -> Option<(DVec3, f64, f64)> {
    let mut state = Sample { position, velocity, spin, time: 0.0 };
    let mut clearance = f64::INFINITY;
    let mut apex = position.y;
    while state.time < 2.2 {
        let (_, bounce, net) = trajectory::step(&mut state, 0.001, p);
        apex = apex.max(state.position.y);
        if let Some((y, z)) = net {
            clearance = y - (NET_TOP + BALL_RADIUS);
            if clearance < 0.0 && z.abs() < NET_HALF_WIDTH { return None; }
        }
        if let Some(b) = bounce {
            return (b.side == -1 && b.position.x < -0.10
                && b.position.x > -TABLE_HALF_LENGTH + 0.06
                && b.position.z.abs() < TABLE_HALF_WIDTH - 0.06
                && clearance.is_finite()).then_some((b.position, clearance, apex));
        }
        if state.position.y < BALL_RADIUS || state.position.x.abs() > 5.0
            || state.position.z.abs() > 3.0 { return None; }
    }
    None
}

pub fn intercept(position: DVec3, velocity: DVec3, spin: DVec3, bounces: i32,
    current: DVec3, speed: f64, planned_x: f64, max_y: f64, p: &PhysicsProfile) -> Option<Sample> {
    intercept_with_chase(position, velocity, spin, bounces, current, speed, planned_x, max_y, p).0
}

pub fn intercept_with_chase(position: DVec3, velocity: DVec3, spin: DVec3, bounces: i32,
    current: DVec3, speed: f64, planned_x: f64, max_y: f64, p: &PhysicsProfile) -> (Option<Sample>, Option<Sample>) {
    let mut best = None;
    let mut best_score = f64::INFINITY;
    let mut best_chase = None;
    let mut best_chase_score = f64::INFINITY;
    let mut previous: Option<Sample> = None;
    trajectory::visit_return_window(position, velocity, spin, bounces, 1.6, p, |sample| {
        // Interpolate the same contact plane between 60 Hz rollout samples.
        // Otherwise a 180 Hz reader rounds the time forward on every tick.
        let mut point = sample.clone();
        if let Some(prev) = &previous {
            let dx = sample.position.x - prev.position.x;
            if planned_x.is_finite() && dx.abs() > 1e-8 {
                let fraction = (planned_x - prev.position.x) / dx;
                if (0.0..=1.0).contains(&fraction) {
                    point.position = prev.position.lerp(sample.position, fraction);
                    point.velocity = prev.velocity.lerp(sample.velocity, fraction);
                    point.spin = prev.spin.lerp(sample.spin, fraction);
                    point.time = prev.time + (sample.time - prev.time) * fraction;
                }
            }
        }
        previous = Some(sample.clone());
        let s = &point;
        let pos = s.position;
        // Net-cord drops can settle inside x=0.20; do not reject a legal
        // contact just because the ball is short. Body/pose limits still
        // decide whether the paddle can actually reach it.
        if pos.x < 0.08 || pos.x > 2.55 || pos.y < 0.85 || pos.y > max_y || pos.z.abs() > 1.28 { return; }
        let travel = current.distance(pos + DVec3::X * 0.05);
        let deficit = (travel - speed * s.time.max(0.0)).max(0.0);
        let chase_score = deficit + (pos.x - 1.55).abs() * 0.12 + (pos.y - 1.02).abs() * 0.15;
        if chase_score < best_chase_score {
            best_chase_score = chase_score;
            best_chase = Some(s.clone());
        }
        // Once acquired, keep the appointment. A backswing deliberately moves away
        // from the contact; applying initial reach tests again would chase it downstream.
        if !planned_x.is_finite() && travel > speed * (s.time - 0.025).max(0.0) { return; }
        // Low descending appointments can be reachable yet leave no legal lift
        // above the table. Prefer the usable height around a short ball's apex;
        // retain the low window as a last resort for genuinely low trajectories.
        let mut score = (pos.x - 1.30).abs() * 0.45 + (pos.y - 1.10).abs() * 0.7
            + travel * 0.15 + (0.96 - pos.y).max(0.0) * 3.0;
        if planned_x.is_finite() { score = (pos.x - planned_x).abs() * 10.0; }
        if !planned_x.is_finite() && s.time < 0.16 { score += 0.6; }
        if score < best_score { best_score = score; best = Some(s.clone()); }
    });
    (best, best_chase)
}

struct Search<'a> {
    contact: DVec3, incoming: DVec3, spin: DVec3, target: DVec3,
    rubber: &'a RubberProfile, profile: &'a PhysicsProfile,
    maximum: f64, requested: Technique, quality: i32, yaw_center: f64, direction: f64,
    style: ShotStyle,
}
impl Search<'_> {
    fn candidate(&self, pitch: f64, yaw: f64, drive: f64, brush: f64, technique: Technique) -> StrokePlan {
        let elevation = pitch.to_radians();
        let angle = self.yaw_center + yaw.to_radians();
        let normal = DVec3::new(-elevation.cos() * angle.cos(), elevation.sin(), elevation.cos() * angle.sin());
        let velocity = if technique == Technique::Feed {
            // Move with the incoming contact's tangent while cushioning its
            // normal component. A passive tilted block creates heavy backspin;
            // this real bat motion produces a softer, easier ball instead.
            let surface = self.incoming + self.spin.cross(-normal * BALL_RADIUS);
            limit(surface - normal * ((surface.x + drive) / normal.x), self.maximum)
        } else {
            limit(DVec3::new(-drive, 0.0, 0.0) + technique.brush(brush, self.direction), self.maximum)
        };
        // Match the driver's complete constant-velocity entry (at most 35 ms).
        // A shorter check accepts brushes whose backswing the table guard clips.
        let center = self.contact - normal * (BALL_RADIUS + 0.006);
        let extent = 0.079 * (1.0 - normal.y * normal.y).max(0.0).sqrt() + 0.006 * normal.y.abs();
        if center.y - velocity.y.max(0.0) * 0.035 < TABLE_TOP + 0.018 + extent {
            return StrokePlan::default();
        }
        let mut out = StrokePlan { front: normal, velocity, technique, pitch, yaw, drive, brush, ..Default::default() };
        if (self.incoming - velocity).dot(normal) >= -0.1 { return out; }
        let r = rubber_contact_detailed(normal, self.incoming, self.spin, velocity, self.rubber, self.profile);
        if !r.valid || r.velocity.x > -0.2 { return out; }
        // Names describe the resulting physical stroke, not just the intention.
        let appropriate = match technique {
            Technique::Push => r.spin.z < -20.0,
            Technique::Topspin | Technique::Counter => r.spin.z > 40.0,
            Technique::Banana => r.spin.z > 30.0 && r.spin.y.abs() > 20.0,
            Technique::Sidespin => r.spin.y.abs() > 30.0,
            Technique::Smash => r.velocity.length() > 8.0,
            _ => true,
        };
        if !appropriate { return out; }
        let Some((pos, clearance, apex)) = landing(self.contact, r.velocity, r.spin, self.profile) else { return out; };
        if technique == Technique::Lob && apex < 1.65 { return out; }
        // Every candidate is a legal physical return. Tactical quality decides among these.
        let margin = (if self.contact.y < 1.0 { 0.10_f64 } else { 0.065 }).max(self.style.clearance);
        let mut score = (pos.x - self.target.x).abs() + (pos.z - self.target.z).abs() * 1.5
            + (margin - clearance).max(0.0) * 20.0;
        if self.style.clearance > 0.0 {
            score += (clearance - self.style.clearance).abs() * 0.35;
        }
        if self.requested == Technique::Feed {
            // A centred, slow, visibly lifted ball gives the player an attack.
            let desired_apex = if self.quality == 1 { 1.55 } else { 1.40 };
            score += (apex - desired_apex).abs() * 2.5
                + (r.velocity.length() - 4.2).abs() * 0.18
                + (r.spin.length() - 40.0).max(0.0) * 0.003;
        } else if self.quality >= 3 {
            let preferred_speed = match self.requested { Technique::Drop | Technique::Push => 4.0,
                Technique::Lob => 4.5, Technique::Smash | Technique::Counter => 12.0, _ => 8.5 };
            score += (r.velocity.length() - preferred_speed * self.style.pace).abs() * if self.quality >= 4 { 0.08 } else { 0.035 };
            if technique != self.requested { score += if self.quality >= 5 { 4.0 } else if self.quality == 4 { 3.0 } else { 1.2 }; }
            if self.quality >= 4 && !matches!(self.requested, Technique::Lob | Technique::Drop | Technique::Push) {
                score += (apex - 1.60).max(0.0) * 1.5;
            }
            if self.requested == Technique::Lob {
                score += (apex - 2.0).abs() * 2.0;
            }
            let spin_goal = match self.requested { Technique::Push => -r.spin.z,
                Technique::Topspin | Technique::Counter | Technique::Banana => r.spin.z,
                Technique::Sidespin => r.spin.y.abs(), _ => 0.0 };
            score += ((100.0 + self.quality as f64 * 15.0) * self.style.spin - spin_goal).max(0.0) * 0.0015;
        } else { score += velocity.length() * 0.025; }
        out.valid = true; out.outgoing = r.velocity; out.spin = r.spin;
        out.landing = pos; out.clearance = clearance; out.score = score;
        out
    }
}

/// Fixed search budget: safety/technique grids followed by at most 16 extra
/// coordinate corrections. Every accepted correction is a legal physical return.
pub fn solve(contact: DVec3, incoming: DVec3, spin: DVec3, target: DVec3,
    maximum: f64, requested: Technique, quality: i32, rubber: &RubberProfile, p: &PhysicsProfile) -> StrokePlan {
    solve_styled(contact, incoming, spin, target, maximum, requested, quality, ShotStyle::default(), rubber, p)
}

pub fn solve_styled(contact: DVec3, incoming: DVec3, spin: DVec3, target: DVec3,
    maximum: f64, requested: Technique, quality: i32, style: ShotStyle,
    rubber: &RubberProfile, p: &PhysicsProfile) -> StrokePlan {
    solve_internal(contact, incoming, spin, target, maximum, requested, quality, style, rubber, p, true)
}

fn solve_internal(contact: DVec3, incoming: DVec3, spin: DVec3, target: DVec3,
    maximum: f64, requested: Technique, quality: i32, style: ShotStyle,
    rubber: &RubberProfile, p: &PhysicsProfile, refine: bool) -> StrokePlan {
    if !contact.is_finite() || !incoming.is_finite() || !spin.is_finite() || !target.is_finite() || !maximum.is_finite()
        || !style.clearance.is_finite() || !style.pace.is_finite() || !style.spin.is_finite() {
        return StrokePlan::default();
    }
    let search = Search { contact, incoming, spin, target, rubber, profile: p,
        maximum: maximum.clamp(0.0, 40.0), requested, quality,
        style: ShotStyle { clearance: style.clearance.clamp(0.0, 0.5),
            pace: style.pace.clamp(0.6, 1.3), spin: style.spin.clamp(0.5, 1.5) },
        yaw_center: (-incoming.z).atan2(incoming.x.max(0.5)) * 0.5,
        direction: if target.z >= contact.z { 1.0 } else { -1.0 } };
    let mut best = StrokePlan::default();
    let aim = ((target.z - contact.z) / (contact.x - target.x).max(0.3)).atan().to_degrees() * 0.6;
    let pitches = if requested == Technique::Feed { [10.0, 25.0, 40.0, 55.0, 70.0] }
        else { [-15.0, 0.0, 15.0, 30.0, 45.0] };
    let drives = if requested == Technique::Feed { [-1.2, -0.5, 0.2, 1.0] }
        else { [0.0, 1.0, 2.2, 3.8] };
    for pitch in pitches {
        for yaw in [aim - 10.0, aim, aim + 10.0] {
            for drive in drives {
                let r = search.candidate(pitch, yaw, drive, 0.0, if requested == Technique::Feed { Technique::Feed } else { Technique::Block });
                if r.score < best.score { best = r; }
            }
        }
    }
    // Spin cancellation can exceed a beginner's bat budget. Keep the easy
    // placement and speed objective, but recover with a real block instead of
    // rejecting the serve and resolving the same impossible feed every read.
    if requested == Technique::Feed && !best.valid {
        for pitch in [-15.0, 0.0, 20.0, 40.0, 60.0] {
            for yaw in [aim - 10.0, aim, aim + 10.0] {
                for drive in [0.0, 0.8, 1.6, 2.4] {
                    let r = search.candidate(pitch, yaw, drive, 0.0, Technique::Block);
                    if r.score < best.score { best = r; }
                }
            }
        }
    }
    // Block already has its complete safety search and no tangential brush.
    if quality >= 3 && requested != Technique::Block {
        let (drive, brush) = match requested {
            Technique::Push => (1.6, 2.0), Technique::Drop => (0.0, 2.0),
            Technique::Smash => (6.0, 0.0), Technique::Counter => (3.8, 5.0),
            Technique::Lob => (0.6, 3.5), Technique::Drive => (3.0, 0.0), _ => (2.2, 4.5) };
        for pitch in [-25.0, -10.0, 5.0, 20.0, 35.0, 50.0, 65.0] {
            for yaw in [aim - 12.0, aim, aim + 12.0] {
                for scale in [0.5, 1.0, 1.5] {
                    let r = search.candidate(pitch, yaw, drive * scale, brush * scale, requested);
                    if r.score < best.score { best = r; }
                }
            }
        }
    }
    if best.valid {
        let base = best.clone();
        for pitch in [base.pitch - 7.5, base.pitch, base.pitch + 7.5] {
            for yaw in [base.yaw - 5.0, base.yaw, base.yaw + 5.0] {
                let step = if requested == Technique::Feed { 0.25 } else { 0.8 };
                let lower = if requested == Technique::Feed { base.drive - step } else { (base.drive - step).max(0.0) };
                for drive in [lower, base.drive, base.drive + step] {
                    let r = search.candidate(pitch, yaw, drive, base.brush, base.technique);
                    if r.score < best.score { best = r; }
                }
            }
        }
        if quality >= 4 && base.brush > 0.0 {
            let base = best.clone();
            for pitch in [base.pitch - 3.75, base.pitch, base.pitch + 3.75] {
                for yaw in [base.yaw - 2.5, base.yaw, base.yaw + 2.5] {
                    for brush in [base.brush * 0.7, base.brush, base.brush * 1.3] {
                        let r = search.candidate(pitch, yaw, base.drive, brush, base.technique);
                        if r.score < best.score { best = r; }
                    }
                }
            }
        }
    }
    if refine && best.valid {
        let mut evaluations = 0;
        // Two bounded coordinate passes; shrinking steps handle discontinuous
        // friction regimes better than an unconstrained numerical Jacobian.
        for scale in [1.0, 0.5] {
            let before = best.score;
            for axis in 0..4 {
                let base = best.clone();
                for sign in [-1.0, 1.0] {
                    let pitch = base.pitch + if axis == 0 { sign * 1.8 * scale } else { 0.0 };
                    let yaw = base.yaw + if axis == 1 { sign * 1.3 * scale } else { 0.0 };
                    let drive = base.drive + if axis == 2 { sign * 0.22 * scale } else { 0.0 };
                    let brush = (base.brush + if axis == 3 { sign * 0.30 * scale } else { 0.0 }).max(0.0);
                    if axis == 3 && base.brush == 0.0 { continue; }
                    let candidate = search.candidate(pitch, yaw, drive, brush, base.technique);
                    evaluations += 1;
                    if candidate.valid && candidate.score + 1e-9 < best.score { best = candidate; }
                }
            }
            if before - best.score < 1e-5 { break; }
        }
        best.local_evaluations = evaluations;
    }
    best
}

#[derive(Debug, Clone, Copy, Default)]
pub struct LeavePlan {
    pub leave: bool,
    pub pass_position: DVec3,
    pub pass_velocity: DVec3,
    pub pass_time: f64,
}

/// True only when an unbounced incoming ball is predicted to miss the AI
/// tabletop. Already legal returns remain playable even beyond the end line.
/// Uses the same 1 ms table geometry as interception, without sample buffers.
pub fn should_leave(position: DVec3, velocity: DVec3, spin: DVec3, bounces: i32, p: &PhysicsProfile) -> bool {
    leave_plan(position, velocity, spin, bounces, p).leave
}

pub fn leave_plan(position: DVec3, velocity: DVec3, spin: DVec3, bounces: i32, p: &PhysicsProfile) -> LeavePlan {
    if bounces != 0 { return LeavePlan::default(); }
    let mut s = Sample { position, velocity, spin, time: 0.0 };
    let mut pass_position = position;
    let mut pass_velocity = velocity;
    let mut pass_time = 0.0;
    let mut crossed_receive_plane = position.x >= 1.58;
    while s.time < 1.6 {
        let (_, bounce, net) = trajectory::step(&mut s, 0.001, p);
        if !crossed_receive_plane {
            pass_position = s.position;
            pass_velocity = s.velocity;
            pass_time = s.time;
            if s.position.x >= 1.58 {
                crossed_receive_plane = true;
            }
        }
        if net.is_some_and(|(y, z)| y < NET_TOP + BALL_RADIUS && z.abs() < NET_HALF_WIDTH) {
            return LeavePlan::default(); // Cloth may redirect it: invalidate/replan on actual touch.
        }
        if let Some(b) = bounce {
            if b.side == 1 { return LeavePlan::default(); }
            if b.side == 0 {
                return LeavePlan { leave: true, pass_position, pass_velocity, pass_time };
            }
        }
        if s.position.x > 0.08 && s.position.y < TABLE_TOP - BALL_RADIUS - 0.03 && s.velocity.y < 0.0 {
            return LeavePlan { leave: true, pass_position, pass_velocity, pass_time };
        }
        if s.position.y < BALL_RADIUS { return LeavePlan::default(); }
    }
    LeavePlan::default() // An uncertain/high flight is not evidence of a missed table.
}

/// A serve is planned over the toss, at most four candidate rollouts per tick.
/// All state is fixed size; even rejected candidates allocate nothing.
#[derive(Debug, Clone)]
pub struct ServeSearch {
    origin: DVec3,
    pub spin: DVec3,
    target: DVec3,
    jitter: DVec3,
    index: usize,
    attempt: usize,
    pub ready: bool,
    pub valid: bool,
    pub velocity: DVec3,
    score: f64,
}
impl Default for ServeSearch {
    fn default() -> Self { Self::new(DVec3::ZERO, DVec3::ZERO, DVec3::ZERO) }
}
impl ServeSearch {
    pub fn new(origin: DVec3, spin: DVec3, target: DVec3) -> Self {
        Self::varied(origin, spin, target, DVec3::ZERO)
    }
    pub fn varied(origin: DVec3, spin: DVec3, target: DVec3, jitter: DVec3) -> Self {
        Self { origin, spin, target, jitter: jitter.clamp(DVec3::splat(-0.2), DVec3::splat(0.2)), index: 0, attempt: 0, ready: false,
            valid: false, velocity: DVec3::ZERO, score: f64::INFINITY }
    }
    pub fn advance(&mut self, budget: usize, p: &PhysicsProfile) -> bool {
        const XS: [f64; 8] = [-2.1, -2.6, -3.1, -3.6, -4.1, -4.6, -5.1, -6.0];
        const YS: [f64; 5] = [-0.8, -1.6, -2.4, -3.2, -4.0];
        const ZS: [f64; 5] = [-1.6, -0.8, 0.0, 0.8, 1.6];
        for _ in 0..budget.min(4) {
            if self.ready { break; }
            // Centre the lateral search on this origin/placement and spin.
            // Jitter is sampled once per serve, so the grid cannot quantise
            // different serves into a handful of identical launch velocities.
            let lateral = (self.target.z - self.origin.z) * 0.9 - self.spin.y * 0.004;
            let velocity = DVec3::new(XS[self.index / 25], YS[self.index / 5 % 5], ZS[self.index % 5] + lateral) + self.jitter;
            if let Some(pos) = serve_landing(self.origin, velocity, self.spin, p) {
                let score = (pos.x - self.target.x).abs() + (pos.z - self.target.z).abs();
                if score < self.score { self.valid = true; self.score = score; self.velocity = velocity; }
            }
            self.index += 1;
            if self.index == 200 {
                if self.valid || self.attempt == 2 { self.ready = true; }
                else {
                    self.attempt += 1;
                    self.index = 0;
                    self.spin = if self.attempt == 1 { self.spin * 0.35 } else { DVec3::ZERO };
                }
            }
        }
        self.ready
    }
}
fn serve_landing(position: DVec3, velocity: DVec3, spin: DVec3, p: &PhysicsProfile) -> Option<DVec3> {
    let mut state = Sample { position, velocity, spin, time: 0.0 };
    let mut own_bounce = false;
    while state.time < 4.0 {
        let (_, bounce, net) = trajectory::step(&mut state, 0.001, p);
        if let Some((y, z)) = net {
            if y < NET_TOP + BALL_RADIUS && y > TABLE_TOP - BALL_RADIUS && z.abs() < NET_HALF_WIDTH { return None; }
        }
        if let Some(b) = bounce {
            if !own_bounce {
                if b.side != 1 { return None; }
                own_bounce = true;
            } else {
                return (b.side == -1 && b.position.z.abs() <= TABLE_HALF_WIDTH * 0.95).then_some(b.position);
            }
        }
        if state.position.y < BALL_RADIUS || state.position.x.abs() > 8.0 || state.position.z.abs() > 6.5 { return None; }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn physical_techniques_land_within_speed_budget() {
        let p = PhysicsProfile::default(); let rubber = RubberProfile::default();
        let mut spins = [DVec3::ZERO; 10];
        for (id, out_spin) in spins.iter_mut().enumerate() {
            let r = solve(DVec3::new(1.25, 1.1, 0.1), DVec3::new(5.0, -1.0, 0.0),
                DVec3::ZERO, DVec3::new(-0.9, TABLE_TOP, -0.4), 12.0, Technique::from_id(id as i32), 6, &rubber, &p);
            assert!(r.valid, "technique {id}"); assert!(r.velocity.length() <= 12.0);
            let predicted = trajectory::evaluate_first_bounce(DVec3::new(1.25, 1.1, 0.1), r.outgoing, r.spin, 2.2, 0.001, &p);
            assert!(predicted.valid && predicted.side == -1);
            assert!(predicted.state.position.distance(r.landing) < 1e-9);
            *out_spin = r.spin;
        }
        assert!(spins[2].distance(spins[3]) > 20.0, "push and topspin create different physical spin");
    }
    #[test]
    fn bounded_local_corrections_never_degrade_a_legal_plan() {
        let p = PhysicsProfile::from_json(include_str!("../../../physics_profiles/measured-v5.json")).unwrap();
        let rubber = &p.rubber_presets["hard"];
        let mut improved = 0;
        for technique in [Technique::Block, Technique::Topspin, Technique::Sidespin, Technique::Push] {
            for z in [-0.45, 0.1, 0.45] {
                let contact = DVec3::new(1.25, 1.1, 0.0);
                let incoming = DVec3::new(5.0, -1.0, 0.0);
                let target = DVec3::new(-0.9, TABLE_TOP, z);
                let coarse = solve_internal(contact, incoming, DVec3::ZERO, target, 12.0, technique, 6,
                    ShotStyle::default(), rubber, &p, false);
                let fine = solve(contact, incoming, DVec3::ZERO, target, 12.0, technique, 6, rubber, &p);
                assert!(coarse.valid && fine.valid && fine.score <= coarse.score);
                assert!(fine.local_evaluations > 0 && fine.local_evaluations <= 16);
                assert!(fine.velocity.length() <= 12.0 + 1e-9);
                let actual = rubber_contact_detailed(fine.front, incoming, DVec3::ZERO, fine.velocity, rubber, &p);
                let actual_landing = landing(contact, actual.velocity, actual.spin, &p).unwrap();
                assert!(actual_landing.0.distance(fine.landing) < 1e-9);
                if fine.score < coarse.score - 1e-5 { improved += 1; }
            }
        }
        assert!(improved >= 4, "local corrections must improve multiple trajectories: {improved}");
    }

    #[test]
    fn continuous_style_changes_real_trajectory_and_rejects_nan() {
        let p = PhysicsProfile::default(); let rubber = RubberProfile::default();
        let shot = |style| solve_styled(DVec3::new(1.25, 1.1, 0.0), DVec3::new(5.0, -1.0, 0.0),
            DVec3::ZERO, DVec3::new(-0.9, TABLE_TOP, -0.3), 12.0, Technique::Topspin, 5, style, &rubber, &p);
        let low = shot(ShotStyle { clearance: 0.08, pace: 1.1, spin: 1.2 });
        let high = shot(ShotStyle { clearance: 0.25, pace: 0.75, spin: 0.7 });
        assert!(low.valid && high.valid);
        assert!(high.clearance > low.clearance + 0.03);
        assert!(high.outgoing.distance(low.outgoing) > 0.1);
        assert!(!shot(ShotStyle { pace: f64::NAN, ..Default::default() }).valid);
    }

    #[test]
    fn chop_has_a_real_downward_brush() {
        let p = PhysicsProfile::from_json(include_str!("../../../physics_profiles/measured-v5.json")).unwrap();
        let rubber = &p.rubber_presets["hard"];
        let r = solve(DVec3::new(0.45, 0.9, 0.0), DVec3::new(5.0, -1.0, 0.0), DVec3::ZERO,
            DVec3::new(-0.9, TABLE_TOP, -0.4), 12.0, Technique::Push, 6, rubber, &p);
        assert!(r.valid && r.technique == Technique::Push);
        assert!(r.velocity.y < 0.0 && r.spin.z < -20.0);
    }

    #[test]
    fn feeds_are_slow_lifted_and_lobs_have_a_real_high_arc() {
        let p = PhysicsProfile::from_json(include_str!("../../../physics_profiles/measured-v5.json")).unwrap();
        let contact = DVec3::new(1.25, 1.1, 0.0);
        for (quality, maximum, rubber) in [(1, 2.6, "soft"), (2, 3.8, "balanced")] {
            let r = solve(contact, DVec3::new(5.0, -1.0, 0.0), DVec3::ZERO,
                DVec3::new(-0.82, TABLE_TOP, 0.0), maximum, Technique::Feed, quality, &p.rubber_presets[rubber], &p);
            assert!(r.valid && r.technique == Technique::Feed);
            let (pos, _, apex) = landing(contact, r.outgoing, r.spin, &p).unwrap();
            assert!(apex > 1.30 && r.outgoing.length() < 6.5, "feed q={quality}: apex={apex} v={:?}", r.outgoing);
            assert!(pos.z.abs() < 0.3 && (-1.25..-0.35).contains(&pos.x));
            assert!(r.spin.length() < 120.0, "feed spin={:?}", r.spin);
        }
        let r = solve(contact, DVec3::new(5.0, -1.0, 0.0), DVec3::ZERO,
            DVec3::new(-0.9, TABLE_TOP, -0.4), 16.0, Technique::Lob, 6, &p.rubber_presets["hard"], &p);
        assert!(r.valid && r.technique == Technique::Lob);
        assert!(landing(contact, r.outgoing, r.spin, &p).unwrap().2 >= 1.65);
    }
    #[test]
    fn recorded_short_serves_choose_a_usable_contact_before_the_second_bounce() {
        let p = PhysicsProfile::from_json(include_str!("../../../physics_profiles/measured-v5.json")).unwrap();
        let fixtures: serde_json::Value = serde_json::from_str(include_str!("../../../tests/fixtures/pico_ai_short_and_own_half.json")).unwrap();
        for shot in fixtures["shots"].as_array().unwrap().iter().take(2) {
            let vector = |key: &str| DVec3::new(shot[key][0].as_f64().unwrap(), shot[key][1].as_f64().unwrap(), shot[key][2].as_f64().unwrap());
            let sample = intercept(vector("origin"), vector("velocity"), vector("spin"), 0,
                DVec3::new(1.58, 0.94, 0.04), 5.2, f64::INFINITY, 1.55, &p).unwrap();
            assert!(sample.position.y > 0.90 && sample.velocity.y > -0.7,
                "short serve must not be acquired on its low descending tail: {sample:?}");
            let plan = solve(sample.position, sample.velocity, sample.spin, DVec3::new(-0.82, TABLE_TOP, 0.0),
                4.0, Technique::Topspin, 3, &p.rubber_presets["balanced"], &p);
            assert!(plan.valid, "selected contact must admit a legal return: {}", shot["name"]);
            assert!(landing(sample.position, plan.outgoing, plan.spin, &p).is_some());
        }
    }

    #[test]
    fn low_brush_keeps_the_full_constant_velocity_entry_above_the_table() {
        let p = PhysicsProfile::from_json(include_str!("../../../physics_profiles/measured-v5.json")).unwrap();
        let contact = DVec3::new(0.839, 0.964, 0.118);
        for technique in [Technique::Topspin, Technique::Drive, Technique::Push] {
            let plan = solve(contact, DVec3::new(2.08, -0.432, -0.031), DVec3::new(-1.4, 3.6, -101.0),
                DVec3::new(-1.025, TABLE_TOP, 0.418), 7.0, technique, 4, &p.rubber_presets["hard"], &p);
            assert!(plan.valid);
            let center_y = contact.y - plan.front.y * (BALL_RADIUS + 0.006);
            let extent = 0.079 * (1.0 - plan.front.y * plan.front.y).sqrt() + 0.006 * plan.front.y.abs();
            assert!(center_y - plan.velocity.y.max(0.0) * 0.035 >= TABLE_TOP + 0.018 + extent);
        }
    }

    #[test]
    fn high_frequency_replanning_keeps_the_same_contact_plane() {
        let p = PhysicsProfile::default();
        let current = DVec3::new(1.65, 1.13, 0.12);
        let mut state = Sample { position: DVec3::new(-1.5, 1.0, -0.1), velocity: DVec3::new(4.5, 3.2, 0.0), spin: DVec3::ZERO, time: 0.0 };
        let first = intercept(state.position, state.velocity, state.spin, 0, current, 40.0, f64::INFINITY, 1.95, &p).unwrap();
        for _ in 0..60 {
            trajectory::step(&mut state, 1.0 / 180.0, &p);
            let next = intercept(state.position, state.velocity, state.spin, 0, current, 40.0, first.position.x, 1.95, &p).unwrap();
            assert!((next.position.x - first.position.x).abs() < 1e-9);
            assert!((state.time + next.time - first.time).abs() < 0.003);
        }
    }
    #[test]
    fn incremental_serve_is_legal_and_finishes_during_toss() {
        let p = PhysicsProfile::default();
        let origin = DVec3::new(1.52, 1.08, 0.1);
        let mut search = ServeSearch::new(origin, DVec3::new(0.0, 120.0, -120.0), DVec3::new(-0.35, TABLE_TOP, -0.4));
        let mut steps = 0;
        while !search.ready && steps < 150 { search.advance(4, &p); steps += 1; }
        assert!(search.ready && search.valid);
        let r = trajectory::evaluate_serve(origin, search.velocity, search.spin, &p);
        assert!(r.valid && r.bounces.len() == 2);
    }
    #[test]
    fn tactical_targets_change_physical_landing() {
        let p = PhysicsProfile::default(); let rubber = RubberProfile::default();
        let shot = |z| solve(DVec3::new(1.25, 1.1, 0.0), DVec3::new(5.0, -1.0, 0.0),
            DVec3::ZERO, DVec3::new(-0.9, TABLE_TOP, z), 12.0, Technique::Sidespin, 6, &rubber, &p);
        let left = shot(-0.5); let right = shot(0.5);
        assert!(left.valid && right.valid);
        assert!(left.landing.z < -0.25 && right.landing.z > 0.25);
    }

    #[test]
    fn novice_fast_drive_reach_chase_fallback_and_leave_plan() {
        let p = PhysicsProfile::from_json(include_str!("../../../physics_profiles/measured-v5.json")).unwrap();
        // Recorded PICO novice fast drives (8.22 m/s and 9.95 m/s) at t=0.175s after human impact,
        // once early visual drift has shifted the ready paddle ~16 cm toward the incoming side:
        let drifted = DVec3::new(1.60, 0.95, -0.14);
        for (pos, vel, bounces) in [
            (DVec3::new(0.22, 0.84, -0.25), DVec3::new(7.6, -1.5, -1.75), 0),
            (DVec3::new(0.45, 0.80, -0.31), DVec3::new(7.3, 2.1, -1.65), 1),
            (DVec3::new(0.38, 0.82, -0.24), DVec3::new(8.8, 2.2, -1.65), 1),
        ] {
            let (sample, chase) = intercept_with_chase(pos, vel, DVec3::ZERO, bounces, drifted, 3.75, f64::INFINITY, 1.55, &p);
            assert!(sample.is_some(), "novice must intercept normal fast drive pos={pos:?} v={vel:?}");
            assert!(chase.is_some());
        }
        // Extreme wide 15.5 m/s corner winner exceeds novice speed, yet still yields a legal chase point.
        let home = DVec3::new(1.58, 0.95, 0.04);
        let (unreachable, chase) = intercept_with_chase(
            DVec3::new(0.95, 0.90, -0.68), DVec3::new(15.0, 1.2, -2.5), DVec3::ZERO, 1, home, 3.75, f64::INFINITY, 1.55, &p);
        assert!(unreachable.is_none());
        let chase = chase.expect("unreachable legal shot still provides chase target");
        assert!(chase.position.x > 0.95 && chase.position.z < -0.68);
        // Out-ball leave_plan records pass position and time near AI receive zone.
        let wide = leave_plan(DVec3::new(-1.5, 1.15, -0.84), DVec3::new(4.0, 2.4, -0.1), DVec3::ZERO, 0, &p);
        assert!(wide.leave && wide.pass_time > 0.2 && wide.pass_position.z < -0.84);
        let long = leave_plan(DVec3::new(-1.5, 1.10, 0.12), DVec3::new(8.0, 4.0, 0.0), DVec3::ZERO, 0, &p);
        assert!(long.leave && long.pass_time > 0.2 && (long.pass_position.x - 1.58).abs() < 0.05);
    }
}
