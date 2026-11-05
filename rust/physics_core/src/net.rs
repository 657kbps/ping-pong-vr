//! Allocation-free single-bow net and swept ball contacts, independent of Godot.
//! Coordinates are net-local metres: X is depth, Y height, Z width.
use glam::{DVec3, Vec3};

// Godot's standard Vector3 stores f32. Preserve its rounding at particle
// operations while sharing the DVec3 core API used by the ball integrator.
fn packed(v: DVec3) -> Vec3 {
    v.as_vec3()
}
fn wide(v: Vec3) -> DVec3 {
    v.as_dvec3()
}

pub const COLUMNS: usize = 20;
pub const ROWS: usize = 6;
pub const PARTICLE_COUNT: usize = (COLUMNS + 1) * (ROWS + 1);
pub const NET_WIDTH: f64 = 1.8;
pub const NET_HEIGHT: f64 = 0.1525;
pub const NET_BOTTOM: f64 = 0.7605;
pub const NET_MASS: f64 = 0.024;
pub const NET_PATCH_MASS: f64 = 0.018;
pub const MAX_DISPLACEMENT: f64 = 0.17;
// Match the full permitted cloth depth; a smaller encoding clips visible dents.
pub const TEXTURE_RANGE: f64 = MAX_DISPLACEMENT;
pub const BALL_RADIUS: f64 = 0.02;
pub const BALL_MASS: f64 = 0.0027;
pub const BALL_INERTIA: f64 = (2.0 / 3.0) * BALL_MASS * BALL_RADIUS * BALL_RADIUS;

#[derive(Clone, Copy, Debug)]
pub struct Constraint {
    pub first: usize,
    pub second: usize,
    pub rest: f64,
    pub stiffness: f64,
}

#[derive(Clone, Copy, Debug, Default)]
pub struct StepMetrics {
    pub max_step_squared: f64,
    pub max_speed_squared: f64,
}

#[derive(Clone, Copy, Debug)]
pub struct BallContact {
    pub position: DVec3,
    pub velocity: DVec3,
    pub spin: DVec3,
    pub contact_position: DVec3,
    pub impact_speed: f64,
    pub touched: bool,
}

#[derive(Clone)]
pub struct SoftNet {
    pub positions: [DVec3; PARTICLE_COUNT],
    pub previous: [DVec3; PARTICLE_COUNT],
    pub velocities: [DVec3; PARTICLE_COUNT],
    pub rest_positions: [DVec3; PARTICLE_COUNT],
    pub inverse_mass: [f64; PARTICLE_COUNT],
    pub constraints: Vec<Constraint>,
    bow_depth: f64,
    bow_speed: f64,
    bow_center: f64,
    bow_weights: [f64; COLUMNS + 1],
}

impl Default for SoftNet {
    fn default() -> Self {
        let mut net = Self {
            positions: [DVec3::ZERO; PARTICLE_COUNT],
            previous: [DVec3::ZERO; PARTICLE_COUNT],
            velocities: [DVec3::ZERO; PARTICLE_COUNT],
            rest_positions: [DVec3::ZERO; PARTICLE_COUNT],
            inverse_mass: [0.0; PARTICLE_COUNT],
            constraints: Vec::new(),
            bow_depth: 0.0,
            bow_speed: 0.0,
            bow_center: 0.0,
            bow_weights: [0.0; COLUMNS + 1],
        };
        net.reset();
        net
    }
}

impl SoftNet {
    pub const fn index(column: usize, row: usize) -> usize {
        row * (COLUMNS + 1) + column
    }

    /// Rebuilds rather than appending topology; safe after edits and repeated resets.
    pub fn reset(&mut self) {
        self.constraints.clear();
        for row in 0..=ROWS {
            for column in 0..=COLUMNS {
                let i = Self::index(column, row);
                let p = wide(packed(DVec3::new(
                    0.0,
                    NET_BOTTOM + NET_HEIGHT * row as f64 / ROWS as f64,
                    (column as f64 / COLUMNS as f64 - 0.5) * NET_WIDTH,
                )));
                self.positions[i] = p;
                self.previous[i] = p;
                self.rest_positions[i] = p;
                self.velocities[i] = DVec3::ZERO;
                self.inverse_mass[i] = if column == 0 || column == COLUMNS {
                    0.0
                } else {
                    (PARTICLE_COUNT as f64 / NET_MASS) as f32 as f64
                };
            }
        }
        self.bow_depth = 0.0;
        self.bow_speed = 0.0;
        self.set_bow_center(0.0);
    }

    fn set_bow_center(&mut self, z: f64) {
        self.bow_center = z.clamp(-NET_WIDTH * 0.5 + 0.001, NET_WIDTH * 0.5 - 0.001);
        for col in 0..=COLUMNS {
            let dz = self.rest_positions[col].z - self.bow_center;
            let radius = if dz < 0.0 { self.bow_center + NET_WIDTH * 0.5 }
                else { NET_WIDTH * 0.5 - self.bow_center }.min(0.36).max(0.001);
            let u = (dz.abs() / radius).min(1.0);
            self.bow_weights[col] = (1.0 - u * u).powi(2);
        }
        self.bow_weights[0] = 0.0;
        self.bow_weights[COLUMNS] = 0.0;
    }

    /// Project explicitly imported debug edits onto the single signed bow.
    /// Normal production calls do not export/import the sample arrays.
    pub fn refresh_mass_shares(&mut self) {
        let mut peak = 0.0_f64;
        let mut peak_index = Self::index(COLUMNS / 2, 0);
        for i in 0..PARTICLE_COUNT {
            let d = self.positions[i].x - self.rest_positions[i].x;
            if self.inverse_mass[i] > 0.0 && d.abs() > peak.abs() {
                peak = d;
                peak_index = i;
            }
        }
        self.bow_depth = peak.clamp(-MAX_DISPLACEMENT, MAX_DISPLACEMENT);
        self.bow_speed = self.velocities[peak_index].x;
        self.set_bow_center(self.rest_positions[peak_index].z);
    }

    fn publish_bow(&mut self, dt: f64) -> StepMetrics {
        let mut metrics = StepMetrics::default();
        for i in 0..PARTICLE_COUNT {
            self.previous[i] = self.positions[i];
            if self.inverse_mass[i] <= 0.0 { continue; }
            let mut p = self.rest_positions[i];
            p.x = (p.x + self.bow_depth * self.bow_weights[i % (COLUMNS + 1)]) as f32 as f64;
            self.positions[i] = p;
            let delta = packed(p) - packed(self.previous[i]);
            if dt > 0.0 { self.velocities[i] = wide(delta / dt as f32); }
            metrics.max_step_squared = metrics.max_step_squared.max(delta.length_squared() as f64);
            metrics.max_speed_squared = metrics.max_speed_squared.max(packed(self.velocities[i]).length_squared() as f64);
        }
        metrics
    }

    /// Exact critically damped scalar return: no gravity, constraint sweeps,
    /// lateral motion or independent modes capable of forming ripple lobes.
    pub fn step(&mut self, dt: f64) -> StepMetrics {
        if !dt.is_finite() || dt <= 0.0 { return StepMetrics::default(); }
        const OMEGA: f64 = 22.0;
        let old = self.bow_depth;
        let c = self.bow_speed + OMEGA * old;
        let decay = (-OMEGA * dt).exp();
        self.bow_depth = ((old + c * dt) * decay).clamp(-MAX_DISPLACEMENT, MAX_DISPLACEMENT);
        self.bow_speed = (self.bow_speed - OMEGA * c * dt) * decay;
        if self.bow_depth * old < 0.0 || (self.bow_depth.abs() < 0.000001 && self.bow_speed.abs() < 0.00005) {
            self.bow_depth = 0.0;
            self.bow_speed = 0.0;
        }
        self.publish_bow(dt)
    }

    pub fn sample_weights(y: f64, z: f64) -> ([usize; 4], [f64; 4]) {
        let u = ((z + NET_WIDTH * 0.5) / NET_WIDTH).clamp(0.0, 1.0) * COLUMNS as f64;
        let v = ((y - NET_BOTTOM) / NET_HEIGHT).clamp(0.0, 1.0) * ROWS as f64;
        let col = (u.floor() as usize).min(COLUMNS);
        let row = (v.floor() as usize).min(ROWS);
        let next_col = (col + 1).min(COLUMNS);
        let next_row = (row + 1).min(ROWS);
        let du = u - col as f64;
        let dv = v - row as f64;
        (
            [
                Self::index(col, row),
                Self::index(next_col, row),
                Self::index(col, next_row),
                Self::index(next_col, next_row),
            ],
            [
                (1.0 - du) * (1.0 - dv),
                du * (1.0 - dv),
                (1.0 - du) * dv,
                du * dv,
            ],
        )
    }

    fn sample(values: &[DVec3; PARTICLE_COUNT], y: f64, z: f64) -> DVec3 {
        let (indices, weights) = Self::sample_weights(y, z);
        wide(
            packed(values[indices[0]]) * weights[0] as f32
                + packed(values[indices[1]]) * weights[1] as f32
                + packed(values[indices[2]]) * weights[2] as f32
                + packed(values[indices[3]]) * weights[3] as f32,
        )
    }

    pub fn sample_position(&self, y: f64, z: f64) -> DVec3 {
        Self::sample(&self.positions, y, z)
    }
    pub fn sample_velocity(&self, y: f64, z: f64) -> DVec3 {
        Self::sample(&self.velocities, y, z)
    }
    pub fn surface_normal(&self, y: f64, z: f64, side: f64) -> DVec3 {
        let center = self.sample_position(y, z).x;
        let slope_y = (self.sample_position(y + 0.006, z).x - center) / 0.006;
        let slope_z = (self.sample_position(y, z + 0.006).x - center) / 0.006;
        let normal = DVec3::new(1.0, -slope_y, -slope_z).normalize();
        if side >= 0.0 {
            normal
        } else {
            -normal
        }
    }

    pub fn apply_patch_impulse(&mut self, _y: f64, z: f64, impulse: DVec3) {
        self.set_bow_center(z);
        self.bow_speed = (self.bow_speed + impulse.x / NET_PATCH_MASS).clamp(-2.0, 2.0);
        // Expose the opposite normal impulse immediately to contact sampling.
        for i in 0..PARTICLE_COUNT {
            if self.inverse_mass[i] > 0.0 {
                self.velocities[i] = DVec3::X * (self.bow_speed * self.bow_weights[i % (COLUMNS + 1)]) as f32 as f64;
            }
        }
    }

    pub fn deform_patch(&mut self, _y: f64, z: f64, direction: DVec3, depth: f64) {
        let dent = direction.x * depth;
        if dent.abs() < 1e-12 { return; }
        self.set_bow_center(z);
        // Scoring-margin samples may repeat at every ball substep. A dent is
        // a requested shape depth, not energy to pump cumulatively into it.
        self.bow_depth = if dent * self.bow_depth <= 0.0 || dent.abs() > self.bow_depth.abs() {
            dent
        } else {
            self.bow_depth
        }.clamp(-MAX_DISPLACEMENT, MAX_DISPLACEMENT);
        self.publish_bow(0.0);
    }

    pub fn paddle_contact(&mut self, center: DVec3, velocity: DVec3) -> bool {
        let radius = 0.082;
        if center.y + radius < NET_BOTTOM || center.y - radius > NET_BOTTOM + NET_HEIGHT
            || center.z.abs() > NET_WIDTH * 0.5 + radius { return false; }
        let offset = center.x - self.sample_position(center.y, center.z).x;
        if offset.abs() > radius + 0.035 { return false; }
        let side = if offset.abs() < 0.0001 { if velocity.x >= 0.0 {1.0} else {-1.0} } else { offset.signum() };
        let normal = self.surface_normal(center.y, center.z, side);
        let approach = velocity.dot(-normal);
        if approach <= 0.01 && offset.abs() >= radius { return false; }
        let depth = (radius - offset.abs()).max(0.0).max((approach * 0.0035).clamp(0.002, 0.028));
        self.deform_patch(center.y, center.z, -normal, depth);
        true
    }

    fn nearest_point(&self, center: DVec3) -> DVec3 {
        let y = center.y.clamp(NET_BOTTOM, NET_BOTTOM + NET_HEIGHT);
        let z = center.z.clamp(-NET_WIDTH * 0.5, NET_WIDTH * 0.5);
        DVec3::new(self.sample_position(y, z).x, y, z)
    }

    /// Swept sphere contact. Applies equal/opposite effective-patch impulses and
    /// cloth deformation; callers own event cooldown and world/local conversion.
    pub fn resolve_ball(
        &mut self,
        previous: DVec3,
        current: DVec3,
        velocity: DVec3,
        spin: DVec3,
        mass: f64,
    ) -> BallContact {
        let mut result = BallContact {
            position: current,
            velocity,
            spin,
            contact_position: DVec3::ZERO,
            impact_speed: 0.0,
            touched: false,
        };
        if !previous.is_finite()
            || !current.is_finite()
            || !velocity.is_finite()
            || !spin.is_finite()
        {
            return result;
        }
        let reach = BALL_RADIUS + 0.0002;
        if previous.y.max(current.y) + reach < NET_BOTTOM
            || previous.y.min(current.y) - reach > NET_BOTTOM + NET_HEIGHT
            || previous.z.min(current.z) > NET_WIDTH * 0.5 + reach
            || previous.z.max(current.z) < -NET_WIDTH * 0.5 - reach
            || (previous.x.min(current.x) > MAX_DISPLACEMENT + reach)
            || (previous.x.max(current.x) < -MAX_DISPLACEMENT - reach)
        {
            return result;
        }
        // Bracket the minimum, then refine it to catch fast crossings between
        // samples. Fixed scratch storage and bounded work at every cadence.
        let mut best_t = 0.0;
        let mut best_distance = f64::INFINITY;
        for k in 0..=16 {
            let t = k as f64 / 16.0;
            let center = previous.lerp(current, t);
            let distance = center.distance_squared(self.nearest_point(center));
            if distance < best_distance {
                best_distance = distance;
                best_t = t;
            }
        }
        let mut lo = (best_t - 1.0 / 16.0).max(0.0);
        let mut hi = (best_t + 1.0 / 16.0).min(1.0);
        for _ in 0..18 {
            let t1 = lo + (hi - lo) / 3.0;
            let t2 = hi - (hi - lo) / 3.0;
            let c1 = previous.lerp(current, t1);
            let c2 = previous.lerp(current, t2);
            if c1.distance_squared(self.nearest_point(c1))
                < c2.distance_squared(self.nearest_point(c2))
            {
                hi = t2;
            } else {
                lo = t1;
            }
        }
        let refined_t = (lo + hi) * 0.5;
        let refined_center = previous.lerp(current, refined_t);
        if refined_center.distance_squared(self.nearest_point(refined_center)) < best_distance {
            best_t = refined_t;
        }
        // Recover the first penetrating point on the incident path. The
        // minimum itself may already be inside the rectangle, where a falling
        // ball has zero distance and would otherwise receive an X normal.
        let penetration_radius = BALL_RADIUS - 0.0004;
        let best_center = previous.lerp(current, best_t);
        if best_center.distance(self.nearest_point(best_center)) < penetration_radius
            && previous.distance(self.nearest_point(previous)) > penetration_radius
        {
            let mut first = 0.0;
            let mut last = best_t;
            for _ in 0..24 {
                let t = (first + last) * 0.5;
                let p = previous.lerp(current, t);
                if p.distance(self.nearest_point(p)) <= penetration_radius {
                    last = t;
                } else {
                    first = t;
                }
            }
            best_t = last;
        }
        let center = previous.lerp(current, best_t);
        let point = self.nearest_point(center);
        let distance = center.distance(point);
        if distance > reach {
            return result;
        }
        let mut normal = if distance < 0.00001 {
            if previous.x >= point.x {
                DVec3::X
            } else {
                -DVec3::X
            }
        } else {
            (center - point) / distance
        };
        // At a plane crossing the nearest sample can land on the outgoing side.
        // The incident side defines the cloth normal, preventing tunnelling.
        let previous_side = previous.x - self.nearest_point(previous).x;
        if normal.y.abs() < 0.45 && normal.x * previous_side < 0.0 {
            normal = -normal;
        }
        let top_tape = normal.y > 0.45;
        if top_tape && normal.x.abs() < 0.035 {
            // A thin crowned tape is an unstable ridge. Resolve its tiny
            // imperfection towards the incident travel/spin, not a flat shelf.
            let travel = velocity.x + spin.z * BALL_RADIUS;
            let side = if travel.abs() > 1e-6 { travel.signum() }
                else if previous_side.abs() > 1e-6 { previous_side.signum() }
                else { 1.0 };
            normal = DVec3::new(side * 0.035, normal.y, normal.z).normalize();
        }
        let contact_offset = -normal * BALL_RADIUS;
        let relative =
            velocity + spin.cross(contact_offset) - self.sample_velocity(point.y, point.z);
        let normal_speed = relative.dot(normal);
        if distance >= BALL_RADIUS - 0.0002 {
            self.deform_patch(point.y, point.z, -normal, 0.0015);
            result.touched = true;
            result.contact_position = point;
            result.impact_speed = (-normal_speed).max(0.15);
            return result;
        }
        if normal_speed >= -1e-6 {
            return result;
        }
        let ball_inverse = 1.0 / mass.max(0.0001);
        // The tensioned top cord is vertically supported by the posts. Treating
        // it as a freely moving 18 g patch leaves the ball moving down into the
        // separation correction on every substep, creating a stable perch.
        let net_inverse = if top_tape { 0.0 } else { 1.0 / NET_PATCH_MASS };
        let restitution = if top_tape { 0.10 } else { 0.16 };
        let impulse_direction = normal;
        let impulse = impulse_direction
            * (-(1.0 + restitution) * normal_speed / (ball_inverse + net_inverse));
        result.velocity += impulse * ball_inverse;
        let tangent = relative - normal * normal_speed;
        let mut friction = DVec3::ZERO;
        if tangent.length() > 0.0001 && impulse.length() > 0.000001 {
            let magnitude =
                (tangent.length() / (ball_inverse + net_inverse + if top_tape { BALL_RADIUS * BALL_RADIUS / BALL_INERTIA } else { 0.0 }))
                    .min((if top_tape { 0.18 } else { 0.30 }) * impulse.length());
            friction = -tangent.normalize() * magnitude;
            result.velocity += friction * ball_inverse;
            result.spin += contact_offset.cross(friction) / BALL_INERTIA;
        }
        if impulse.length() > 0.000001 && !top_tape {
            self.apply_patch_impulse(point.y, point.z, -(impulse + friction));
        }
        let dent = if top_tape {
            0.0015
        } else {
            (-normal_speed * 0.0055).clamp(0.004, 0.05)
        };
        self.deform_patch(point.y, point.z, -normal, dent);
        result.position = point + normal * (BALL_RADIUS + 0.0015);
        result.contact_position = point;
        result.impact_speed = (-normal_speed).max(0.0);
        result.touched = true;
        result
    }

    pub fn write_displacement_rgba(&self, output: &mut [u8]) {
        assert_eq!(output.len(), PARTICLE_COUNT * 4);
        for i in 0..PARTICLE_COUNT {
            let d = self.positions[i] - self.rest_positions[i];
            for (channel, value) in [d.x, d.y, d.z].into_iter().enumerate() {
                // Image.set_pixel first stores a float Color, then truncates
                // its [0,255] channel. In particular neutral 0.5 encodes as127.
                let color = (value * (0.5 / TEXTURE_RANGE) + 0.5).clamp(0.0, 1.0) as f32;
                output[i * 4 + channel] = (color * 255.0) as u8;
            }
            output[i * 4 + 3] = 255;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn modal_bow_is_single_signed_bounded_and_has_no_vertical_ripples() {
        for center in [-0.83, -0.13, 0.0, 0.41, 0.87] {
            for side in [-1.0, 1.0] {
                let mut net = SoftNet::default();
                net.deform_patch(0.84, center, DVec3::X * side, 0.05);
                for _ in 0..90 {
                    let mut rising = true;
                    let mut previous = 0.0;
                    for col in 0..=COLUMNS {
                        let x = net.positions[col].x.abs();
                        if x < previous - 1e-9 { rising = false; }
                        if x > previous + 1e-9 { assert!(rising, "secondary lobe"); }
                        assert!(x <= MAX_DISPLACEMENT);
                        for row in 0..=ROWS {
                            let i = SoftNet::index(col, row);
                            assert_eq!(net.positions[i].x, net.positions[col].x);
                            assert_eq!(net.positions[i].y, net.rest_positions[i].y);
                            assert_eq!(net.positions[i].z, net.rest_positions[i].z);
                            assert!(net.positions[i].x * side >= 0.0);
                        }
                        previous = x;
                    }
                    net.step(1.0 / 180.0);
                }
            }
        }
    }

    #[test]
    fn modal_return_is_monotone_and_opposite_contacts_replace_the_lobe() {
        let mut net = SoftNet::default();
        for _ in 0..20 { net.deform_patch(0.84, 0.13, DVec3::X, 0.05); }
        assert!(net.positions.iter().all(|p| p.x <= MAX_DISPLACEMENT));
        let mut peak = MAX_DISPLACEMENT;
        for _ in 0..360 {
            net.step(1.0 / 180.0);
            let next = net.positions.iter().map(|p| p.x).fold(0.0, f64::max);
            assert!(next <= peak + 1e-9);
            assert!(net.positions.iter().all(|p| p.x >= 0.0));
            peak = next;
        }
        assert_eq!(net.positions, net.rest_positions);
        assert!(net.velocities.iter().all(|v| *v == DVec3::ZERO));
        net.deform_patch(0.84, -0.3, DVec3::X, 0.05);
        net.deform_patch(0.84, 0.3, -DVec3::X, 0.02);
        assert!(net.positions.iter().all(|p| p.x <= 0.0));
    }

    #[test]
    fn topology_reset_and_bindings_are_stable() {
        let mut net = SoftNet::default();
        let count = net.constraints.len();
        assert_eq!(count, 0);
        net.deform_patch(0.83, 0.13, DVec3::X, 0.04);
        for _ in 0..180 {
            net.step(1.0 / 180.0);
        }
        for row in 0..=ROWS {
            for col in [0, COLUMNS] {
                let i = SoftNet::index(col, row);
                assert_eq!(net.positions[i], net.rest_positions[i]);
            }
        }
        net.reset();
        net.reset();
        assert_eq!(net.constraints.len(), count);
        assert_eq!(net.positions, net.rest_positions);
        assert!(net.velocities.iter().all(|v| *v == DVec3::ZERO));
    }
    #[test]
    fn swept_ball_transfers_momentum_and_dents_cloth() {
        for side in [-1.0, 1.0] {
            let mut net = SoftNet::default();
            let result = net.resolve_ball(
                DVec3::new(side * 0.2, 0.84, 0.13),
                DVec3::new(-side * 0.2, 0.84, 0.13),
                DVec3::new(-side * 42.0, 0.7, 0.0),
                DVec3::ZERO,
                BALL_MASS,
            );
            assert!(result.touched);
            assert!(result.position.x * side > 0.0);
            assert!(result.velocity.x.abs() < 10.0);
            assert!(net.velocities.iter().any(|v| v.x * side < 0.0));
            assert!(net.positions.iter().any(|p| p.x * side < -0.004));
            assert!(result.spin.length() > 0.0);
        }
    }
    #[test]
    fn top_tape_and_clear_miss() {
        let mut net = SoftNet::default();
        let top = NET_BOTTOM + NET_HEIGHT;
        let hit = net.resolve_ball(
            DVec3::new(0.0, top + 0.03, 0.1),
            DVec3::new(0.0, top + 0.01, 0.1),
            DVec3::new(2.0, -3.0, 0.0),
            DVec3::ZERO,
            BALL_MASS,
        );
        assert!(hit.touched);
        assert!(hit.velocity.x > 0.0 && hit.velocity.x < 3.0);
        assert!(hit.spin.length() > 0.0, "tape transfers tangential spin");
        assert!(hit.velocity.y > -1.0);
        net.reset();
        let fast = net.resolve_ball(
            DVec3::new(0.0, top + 0.03, 0.1),
            DVec3::new(0.0, top - 0.03, 0.1),
            DVec3::new(2.0, -42.0, 0.0),
            DVec3::ZERO,
            BALL_MASS,
        );
        assert!(fast.touched);
        assert!(fast.position.y > top + BALL_RADIUS);
        assert!(fast.velocity.length() < DVec3::new(2.0, -42.0, 0.0).length());
        assert!(fast.velocity.y > -3.0);
        let miss = net.resolve_ball(
            DVec3::new(-0.2, top + 0.1, 0.0),
            DVec3::new(0.2, top + 0.1, 0.0),
            DVec3::X * 7.0,
            DVec3::ZERO,
            BALL_MASS,
        );
        assert!(!miss.touched);
    }
    #[test]
    fn top_tape_does_not_form_a_shelf_for_slow_or_spinning_balls() {
        let top = NET_BOTTOM + NET_HEIGHT;
        for x in [-0.012, -0.003, 0.0, 0.003, 0.012] {
            for vx in [-0.3, 0.0, 0.3] {
                for spin_z in [-100.0, 0.0, 100.0] {
                    let mut net = SoftNet::default();
                    let mut pos = DVec3::new(x, top + 0.025, 0.13);
                    let mut vel = DVec3::new(vx, -0.1, 0.0);
                    let mut spin = DVec3::Z * spin_z;
                    let mut first_touch = None;
                    for tick in 0..600 {
                        vel.y -= 9.80665 * 0.001;
                        let hit = net.resolve_ball(pos, pos + vel * 0.001, vel, spin, BALL_MASS);
                        if hit.touched && first_touch.is_none() { first_touch = Some(tick); }
                        pos = hit.position; vel = hit.velocity; spin = hit.spin;
                        if tick % 6 == 0 { net.step(0.006); }
                        assert!(pos.is_finite() && vel.is_finite() && spin.is_finite());
                    }
                    if x == 0.0 && vx == 0.0 {
                        assert!(first_touch.is_some_and(|t| t < 35), "late first touch");
                    }
                    assert!(pos.y < top - 0.03 || pos.x.abs() > 0.06,
                        "perch: x={x} vx={vx} spin={spin_z}, end={pos:?}");
                }
            }
        }
    }
    #[test]
    fn settles_and_texture_has_correct_layout() {
        let mut net = SoftNet::default();
        net.deform_patch(0.83, 0.13, DVec3::X, 0.04);
        for _ in 0..180 {
            net.step(1.0 / 180.0);
        }
        assert!(net.positions.iter().map(|p| p.x.abs()).fold(0.0, f64::max) < 0.024);
        net.reset();
        let mut data = [0; PARTICLE_COUNT * 4];
        net.write_displacement_rgba(&mut data);
        assert!(data
            .chunks_exact(4)
            .all(|pixel| pixel == [127, 127, 127, 255]));
        let i = SoftNet::index(10, 0);
        net.positions[i].x += TEXTURE_RANGE;
        net.write_displacement_rgba(&mut data);
        assert_eq!(data[i * 4], 255);
    }
    #[test]
    fn paddle_and_imported_support_edits_work() {
        let mut net = SoftNet::default();
        assert!(net.paddle_contact(DVec3::new(-0.055, 0.845, 0.18), DVec3::X * 2.5));
        assert!(net.positions.iter().any(|p| p.x.abs() > 0.002));
        let i = SoftNet::index(10, ROWS);
        net.rest_positions[i].y = (net.rest_positions[i].y + 0.001) as f32 as f64;
        net.step(1.0 / 180.0);
        assert_eq!(net.positions[i].y, net.rest_positions[i].y);
    }
}
