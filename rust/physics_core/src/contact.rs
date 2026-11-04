use crate::{profile::sample_curve, *};
use serde::{Deserialize, Serialize};
use std::f64::consts::PI;

pub const AIR_DENSITY: f64 = 1.225;
/// Converts the dimensionless Sony AI CD into the runtime `k` in 1/m.
pub const AIR_DRAG_PER_CD: f64 =
    0.5 * AIR_DENSITY * PI * BALL_RADIUS * BALL_RADIUS / BALL_MASS;
/// Converts the dimensionless Sony AI CM into the runtime Magnus multiplier.
pub const AIR_MAGNUS_PER_CM: f64 =
    AIR_DENSITY * (4.0 / 3.0 * PI * BALL_RADIUS * BALL_RADIUS * BALL_RADIUS) / BALL_MASS;

fn drag_row_cd(row: &crate::profile::DragRow, spin_ratio: f64) -> f64 {
    sample_curve(&row.spin_points, &row.cd_values, spin_ratio)
}

fn magnus_row_cm(row: &crate::profile::MagnusRow, omega: f64) -> f64 {
    let value = if omega <= row.omega_b {
        row.m1 * omega + row.s
    } else {
        row.a * omega * omega + row.b * omega + row.c
    };
    value.max(0.0)
}

/// Sony AI CD(Re, Sp): piecewise-linear in spin ratio at each measured speed,
/// linearly interpolated between speeds and extrapolated to 30 m/s from the
/// last two measured rows, with a nonnegative floor to preserve dissipation.
/// Beyond 30 m/s (or the last measured speed, if larger), the endpoint is held.
pub fn drag_cd(v: f64, spin: DVec3, tables: &crate::profile::AeroTables) -> f64 {
    let spin_ratio = if v.abs() > 0.0001 {
        spin.length() * BALL_RADIUS / v.abs()
    } else {
        0.0
    };
    drag_cd_at(v, spin_ratio, tables)
}

fn drag_cd_at(v: f64, spin_ratio: f64, tables: &crate::profile::AeroTables) -> f64 {
    let rows = &tables.drag_rows;
    if v <= rows[0].speed {
        return drag_row_cd(&rows[0], spin_ratio);
    }
    for index in 1..rows.len() {
        if v <= rows[index].speed {
            let previous = &rows[index - 1];
            let current = &rows[index];
            let t = (v - previous.speed) / (current.speed - previous.speed);
            let previous_cd = drag_row_cd(previous, spin_ratio);
            let current_cd = drag_row_cd(current, spin_ratio);
            return previous_cd + (current_cd - previous_cd) * t;
        }
    }
    let previous = &rows[rows.len() - 2];
    let current = &rows[rows.len() - 1];
    let extrapolated_speed = v.min(30.0_f64.max(current.speed));
    let t = (extrapolated_speed - previous.speed) / (current.speed - previous.speed);
    let previous_cd = drag_row_cd(previous, spin_ratio);
    let current_cd = drag_row_cd(current, spin_ratio);
    // A declining high-spin tail may cross zero outside the measured domain.
    // Extrapolation may remove drag, but must never supply energy to the ball.
    (previous_cd + (current_cd - previous_cd) * t).max(0.0)
}

/// Sony AI CM(v, |omega|): piecewise linear/quadratic in spin magnitude at
/// each measured effective speed, linearly interpolated between speeds and
/// clipped outside the measured 2.0-17.0 m/s range.
pub fn magnus_cm(v: f64, spin: DVec3, tables: &crate::profile::AeroTables) -> f64 {
    magnus_cm_at(v, spin.length(), tables)
}

fn magnus_cm_at(v: f64, omega: f64, tables: &crate::profile::AeroTables) -> f64 {
    let rows = &tables.magnus_rows;
    let speed = v.clamp(rows[0].speed, rows[rows.len() - 1].speed);
    for index in 1..rows.len() {
        if speed <= rows[index].speed {
            let previous = &rows[index - 1];
            let current = &rows[index];
            let t = (speed - previous.speed) / (current.speed - previous.speed);
            let previous_cm = magnus_row_cm(previous, omega);
            let current_cm = magnus_row_cm(current, omega);
            return previous_cm + (current_cm - previous_cm) * t;
        }
    }
    magnus_row_cm(&rows[rows.len() - 1], omega)
}

pub fn aero_coefficients(v: DVec3, spin: DVec3, p: &PhysicsProfile) -> (f64, f64) {
    let speed = v.length();
    if let Some(tables) = &p.aero_tables {
        let spin_ratio = if speed > 0.0001 {
            spin.length() * BALL_RADIUS / speed
        } else {
            0.0
        };
        return (
            drag_cd_at(speed, spin_ratio, tables) * AIR_DRAG_PER_CD,
            magnus_cm_at(speed, spin.length(), tables) * AIR_MAGNUS_PER_CM,
        );
    }
    let drag = sample_curve(&p.drag_speed_points, &p.drag_speed_values, speed);
    let spin_ratio = spin.length() * BALL_RADIUS / speed.max(0.0001);
    let magnus = p.magnus_coeff
        * sample_curve(&p.magnus_speed_points, &p.magnus_speed_values, speed)
        * (p.magnus_spin_ratio_knee / spin_ratio.max(0.0001)).clamp(p.magnus_saturation_floor, 1.0);
    (drag, magnus)
}

pub fn air_acceleration(v: DVec3, spin: DVec3, p: &PhysicsProfile) -> DVec3 {
    let speed = v.length();
    if speed <= 0.0001 {
        return GRAVITY;
    }
    let (drag, magnus) = aero_coefficients(v, spin, p);
    GRAVITY - v * (drag * speed) + spin.cross(v) * magnus
}

pub fn rubber_normal_restitution(
    rubber: &RubberProfile,
    normal_speed: f64,
    p: &PhysicsProfile,
) -> f64 {
    if let Some(slope) = rubber.restitution_slope_per_m_s {
        (rubber.restitution_at_rest + slope * normal_speed).clamp(0.40, 0.95)
    } else {
        rubber.restitution_at_speed
            + (rubber.restitution_at_rest - rubber.restitution_at_speed)
                * (-normal_speed / p.rubber_speed_decay).exp()
    }
}
pub fn table_coefficients(normal_speed: f64, p: &PhysicsProfile) -> (f64, f64) {
    if p.table_speed_points.is_empty() {
        (p.table_restitution, p.table_friction)
    } else {
        (
            sample_curve(
                &p.table_speed_points,
                &p.table_restitution_values,
                normal_speed.abs(),
            ),
            sample_curve(
                &p.table_speed_points,
                &p.table_friction_values,
                normal_speed.abs(),
            ),
        )
    }
}
pub fn table_bounce(v: DVec3, spin: DVec3, p: &PhysicsProfile) -> (DVec3, DVec3) {
    let (restitution, friction_coefficient) = table_coefficients(v.y.abs(), p);
    let contact = DVec3::new(v.x, 0.0, v.z) + spin.cross(-DVec3::Y * BALL_RADIUS);
    let mut out = DVec3::new(v.x, -v.y * restitution, v.z);
    let mut friction = DVec3::ZERO;
    if contact.length() > 0.0001 {
        friction = -contact.normalize()
            * (0.4 * contact.length()).min(friction_coefficient * (1.0 + restitution) * v.y.abs());
        out += friction;
    }
    (
        limit(out, BALL_MAX_SPEED),
        limit(
            spin - DVec3::Y.cross(friction) * (1.5 / BALL_RADIUS),
            BALL_MAX_SPIN,
        ),
    )
}
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ContactResult {
    pub valid: bool,
    pub velocity: DVec3,
    pub spin: DVec3,
    pub normal_speed: f64,
    pub tangential_speed: f64,
    pub normal_restitution: f64,
    pub lateral_restitution: f64,
    pub friction: f64,
    pub contact_delta: DVec3,
    pub reached_frictional_limit: bool,
}
pub fn rubber_contact(
    normal: DVec3,
    incoming: DVec3,
    spin: DVec3,
    paddle_v: DVec3,
    rubber: &RubberProfile,
    p: &PhysicsProfile,
) -> (DVec3, DVec3) {
    let r = rubber_contact_detailed(normal, incoming, spin, paddle_v, rubber, p);
    (r.velocity, r.spin)
}
pub fn rubber_contact_detailed(
    normal: DVec3,
    incoming: DVec3,
    spin: DVec3,
    paddle_v: DVec3,
    rubber: &RubberProfile,
    p: &PhysicsProfile,
) -> ContactResult {
    let n = normal.normalize_or_zero();
    let relative = incoming + spin.cross(-n * BALL_RADIUS) - paddle_v;
    let signed = relative.dot(n);
    let mut r = ContactResult {
        valid: false,
        velocity: incoming,
        spin,
        normal_speed: (-signed).max(0.0),
        tangential_speed: 0.0,
        normal_restitution: 0.0,
        lateral_restitution: rubber.lateral_restitution,
        friction: rubber.friction,
        contact_delta: DVec3::ZERO,
        reached_frictional_limit: false,
    };
    if signed >= -0.02 || n == DVec3::ZERO {
        return r;
    }
    let restitution = rubber_normal_restitution(rubber, r.normal_speed, p);
    let tangent = relative - n * signed;
    let delta = -tangent * (1.0 + rubber.lateral_restitution);
    let max_delta = 2.5 * rubber.friction * (1.0 + restitution) * r.normal_speed;
    let delta_limited = delta.clamp_length_max(max_delta);
    let mut out = incoming + n * ((1.0 + restitution) * r.normal_speed) + delta_limited / 2.5;
    let mut out_spin = spin - n.cross(delta_limited) * (0.6 / BALL_RADIUS);
    if let Some(damping) = rubber.spin_damping {
        let normal_spin = out_spin.dot(n);
        out_spin += n * (normal_spin * (damping - 1.0));
    }
    if rubber.throw_coefficient > 1.0 {
        out += n * ((rubber.throw_coefficient - 1.0) * delta_limited.length());
    }
    let energy = |v: DVec3, s: DVec3| {
        0.5 * BALL_MASS * (v - paddle_v).length_squared() + 0.5 * BALL_INERTIA * s.length_squared()
    };
    let before = energy(incoming, spin);
    let after = energy(out, out_spin);
    if after > before && after > 0.0000001 {
        let scale = (before / after).sqrt();
        out = incoming + (out - incoming) * scale;
        out_spin = spin + (out_spin - spin) * scale;
    }
    r.valid = true;
    r.velocity = limit(out, BALL_MAX_SPEED);
    r.spin = limit(out_spin, BALL_MAX_SPIN);
    r.tangential_speed = tangent.length();
    r.normal_restitution = restitution;
    r.contact_delta = delta_limited;
    r.reached_frictional_limit = delta.length() > max_delta;
    r
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn air_matches_reference() {
        let p = PhysicsProfile::default();
        assert_eq!(air_acceleration(DVec3::ZERO, DVec3::ZERO, &p), GRAVITY);
        let a = air_acceleration(DVec3::new(6.0, 0.0, 0.0), DVec3::ZERO, &p);
        assert!((a.x + 4.608).abs() < 1e-12);
    }
    #[test]
    fn extrapolated_drag_never_adds_energy_and_retains_positive_tails() {
        let mut p = PhysicsProfile::from_json(include_str!(
            "../../../physics_profiles/measured-v4.json"
        ))
        .unwrap();
        // The zero-spin tail remains positive; the high-spin tail crosses zero.
        p.aero_tables.as_mut().unwrap().drag_rows = vec![
            DragRow {
                speed: 12.5,
                spin_points: vec![0.0, 2.0],
                cd_values: vec![0.5, 0.8],
            },
            DragRow {
                speed: 17.5,
                spin_points: vec![0.0, 2.0],
                cd_values: vec![0.45, 0.2],
            },
        ];
        p.validate().unwrap();
        let tables = p.aero_tables.as_ref().unwrap();
        assert!((drag_cd_at(30.0, 0.0, tables) - 0.325).abs() < 1e-12);
        assert_eq!(drag_cd_at(30.0, 2.0, tables), 0.0);
        assert_eq!(drag_cd_at(42.0, 0.0, tables), drag_cd_at(30.0, 0.0, tables));
        for speed_step in 1..=420 {
            let speed = speed_step as f64 * 0.1;
            let velocity = DVec3::X * speed;
            for spin_ratio_step in 0..=40 {
                let spin_ratio = spin_ratio_step as f64 * 0.05;
                let spin = DVec3::Z * (spin_ratio * speed / BALL_RADIUS);
                let acceleration = air_acceleration(velocity, spin, &p) - GRAVITY;
                assert!(acceleration.is_finite());
                assert!(acceleration.dot(velocity) <= 1e-10);
            }
        }
        // Tables may extend past 30 m/s. Do not jump backwards to the value at
        // 30 as soon as the query leaves their measured domain.
        let tables = p.aero_tables.as_mut().unwrap();
        tables.drag_rows[0].speed = 25.0;
        tables.drag_rows[1].speed = 35.0;
        assert!((drag_cd_at(36.0, 0.0, tables) - 0.45).abs() < 1e-12);
    }

    #[test]
    fn normal_and_sliding_table() {
        let p = PhysicsProfile::default();
        let (v, s) = table_bounce(DVec3::new(0.0, -4.0, 0.0), DVec3::ZERO, &p);
        assert!((v.y - 3.66).abs() < 1e-12);
        assert_eq!(s, DVec3::ZERO);
        let (v, s) = table_bounce(DVec3::new(10.0, -4.0, 0.0), DVec3::ZERO, &p);
        assert!(v.x < 10.0 && s.z < 0.0);
    }
    #[test]
    fn table_impact_speed_curves_interpolate_and_override_scalars() {
        let mut p = PhysicsProfile::default();
        p.table_speed_points = vec![0.0, 10.0];
        p.table_restitution_values = vec![0.95, 0.75];
        p.table_friction_values = vec![0.2, 0.4];
        p.validate().unwrap();
        let (e, mu) = table_coefficients(5.0, &p);
        assert!((e - 0.85).abs() < 1e-12);
        assert!((mu - 0.3).abs() < 1e-12);
        let (v, _) = table_bounce(DVec3::new(0.0, -5.0, 0.0), DVec3::ZERO, &p);
        assert!((v.y - 4.25).abs() < 1e-12);
        p.table_restitution_values.pop();
        assert!(p.validate().is_err());
    }
    #[test]
    fn rubber_receding_and_passive() {
        let p = PhysicsProfile::default();
        let r = RubberProfile::default();
        assert!(
            !rubber_contact_detailed(DVec3::X, DVec3::X, DVec3::ZERO, DVec3::ZERO, &r, &p).valid
        );
        let (v, s) = rubber_contact(
            -DVec3::X,
            DVec3::new(8.0, 2.0, 1.0),
            DVec3::ZERO,
            DVec3::ZERO,
            &r,
            &p,
        );
        assert!(v.x < 0.0);
        assert!(
            BALL_MASS * v.length_squared() + BALL_INERTIA * s.length_squared()
                <= BALL_MASS * 69.0 + 1e-12
        );
    }
}
