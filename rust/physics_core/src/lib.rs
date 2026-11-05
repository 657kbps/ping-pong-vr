//! Engine-independent, metre/second/radian physics in double precision.
pub mod ai;
pub mod ball;
pub mod contact;
pub mod net;
pub mod profile;
pub mod trajectory;
pub use contact::{
    aero_coefficients, air_acceleration, drag_cd, magnus_cm, rubber_contact,
    rubber_contact_detailed, rubber_normal_restitution, table_bounce, table_coefficients,
    ContactResult, AIR_DRAG_PER_CD, AIR_MAGNUS_PER_CM,
};
pub use glam::DVec3;
pub use profile::{AeroTables, DragRow, MagnusRow, PhysicsProfile, RubberProfile};

pub const BALL_RADIUS: f64 = 0.02;
pub const BALL_MASS: f64 = 0.0027;
pub const BALL_INERTIA: f64 = (2.0 / 3.0) * BALL_MASS * BALL_RADIUS * BALL_RADIUS;
pub const BALL_MAX_SPEED: f64 = 42.0;
pub const BALL_MAX_SPIN: f64 = 900.0;
pub const TABLE_TOP: f64 = 0.76;
pub const TABLE_SURFACE: f64 = TABLE_TOP + BALL_RADIUS;
pub const TABLE_HALF_LENGTH: f64 = 1.37;
pub const TABLE_HALF_WIDTH: f64 = 0.7625;
pub const NET_TOP: f64 = TABLE_TOP + 0.1525;
pub const NET_HALF_WIDTH: f64 = 0.915;
pub const GRAVITY: DVec3 = DVec3::new(0.0, -9.80665, 0.0);

pub fn on_table(p: DVec3, margin: f64) -> bool {
    p.x.abs() <= TABLE_HALF_LENGTH + margin && p.z.abs() <= TABLE_HALF_WIDTH + margin
}
pub fn side(x: f64) -> i32 {
    if x > 0.0 {
        1
    } else {
        -1
    }
}
pub fn limit(v: DVec3, maximum: f64) -> DVec3 {
    v.clamp_length_max(maximum)
}

/// Shared semi-implicit flight integration. Collision callers split at impact times.
/// Every substep is <=1ms, independent of Godot's frame/physics tick cadence.
pub fn integrate_flight(
    mut position: DVec3,
    mut velocity: DVec3,
    mut spin: DVec3,
    dt: f64,
    profile: &PhysicsProfile,
) -> (DVec3, DVec3, DVec3) {
    if !dt.is_finite() || dt <= 0.0 {
        return (position, velocity, spin);
    }
    let steps = (dt / 0.001).ceil() as usize;
    let h = dt / steps as f64;
    let decay = (-profile.spin_decay * h).exp();
    for _ in 0..steps {
        velocity += air_acceleration(velocity, spin, profile) * h;
        spin *= decay;
        position += velocity * h;
    }
    (position, velocity, spin)
}
