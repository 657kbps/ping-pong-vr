use glam::DVec3;
use godot::classes::{IRefCounted, RefCounted};
use godot::prelude::*;
use pingpong_core::{PhysicsProfile, RubberProfile};
mod ball_bridge;
mod net_bridge;
mod trajectory_bridge;
struct PingPongExtension;
#[gdextension]
unsafe impl ExtensionLibrary for PingPongExtension {}

pub(crate) fn to_core(v: Vector3) -> DVec3 {
    DVec3::new(v.x as f64, v.y as f64, v.z as f64)
}
pub(crate) fn to_godot(v: DVec3) -> Vector3 {
    Vector3::new(v.x as f32, v.y as f32, v.z as f32)
}
pub(crate) fn rubber_from_dict(d: &VarDictionary) -> RubberProfile {
    let default = RubberProfile::default();
    let value = |key: &str, fallback: f64| {
        d.get(key)
            .and_then(|v| v.try_to::<f64>().ok())
            .filter(|v| v.is_finite())
            .unwrap_or(fallback)
    };
    RubberProfile {
        name: d
            .get("name")
            .and_then(|v| v.try_to::<GString>().ok())
            .map(|v| v.to_string())
            .unwrap_or(default.name),
        restitution_at_rest: value("restitution_at_rest", default.restitution_at_rest),
        restitution_at_speed: value("restitution_at_speed", default.restitution_at_speed),
        friction: value("friction", default.friction),
        lateral_restitution: value("lateral_restitution", default.lateral_restitution),
        throw_coefficient: value("throw_coefficient", default.throw_coefficient),
        restitution_slope_per_m_s: d
            .get("restitution_slope_per_m_s")
            .and_then(|v| v.try_to::<f64>().ok()),
        spin_damping: d
            .get("spin_damping")
            .and_then(|v| v.try_to::<f64>().ok()),
    }
    .normalized()
}
fn rubber_dict(r: &RubberProfile) -> VarDictionary {
    let mut out = dict! {"name" => r.name.as_str(),"restitution_at_rest" => r.restitution_at_rest,
    "restitution_at_speed" => r.restitution_at_speed,"friction" => r.friction,"lateral_restitution" => r.lateral_restitution,"throw_coefficient" => r.throw_coefficient};
    if let Some(value) = r.restitution_slope_per_m_s {
        out.set("restitution_slope_per_m_s", value);
    }
    if let Some(value) = r.spin_damping {
        out.set("spin_damping", value);
    }
    out
}
#[derive(GodotClass)]
#[class(base=RefCounted)]
pub struct PingPongPhysics {
    pub(crate) profile: PhysicsProfile,
    base: Base<RefCounted>,
}
#[godot_api]
impl IRefCounted for PingPongPhysics {
    fn init(base: Base<RefCounted>) -> Self {
        Self {
            profile: PhysicsProfile::default(),
            base,
        }
    }
}
#[godot_api]
impl PingPongPhysics {
    /// Atomic load: invalid input preserves the last valid profile.
    #[func]
    fn load_profile_json(&mut self, text: GString) -> bool {
        match PhysicsProfile::from_json(&text.to_string()) {
            Ok(p) => {
                self.profile = p;
                true
            }
            Err(_) => false,
        }
    }
    #[func]
    fn profile_json(&self) -> GString {
        serde_json::to_string(&self.profile)
            .unwrap()
            .as_str()
            .into()
    }
    #[func]
    fn profile_id(&self) -> GString {
        self.profile.profile_id.as_str().into()
    }
    #[func]
    fn rubber_preset(&self, name: GString) -> VarDictionary {
        rubber_dict(
            self.profile
                .rubber_presets
                .get(&name.to_string().to_lowercase())
                .or_else(|| self.profile.rubber_presets.get("balanced"))
                .unwrap_or(&RubberProfile::default()),
        )
    }
    #[func]
    fn air_acceleration(&self, velocity: Vector3, spin: Vector3) -> Vector3 {
        to_godot(pingpong_core::air_acceleration(
            to_core(velocity),
            to_core(spin),
            &self.profile,
        ))
    }
    #[func]
    fn drag_coefficient(&self, speed: f64) -> f64 {
        if let Some(tables) = &self.profile.aero_tables {
            return pingpong_core::drag_cd(speed.max(0.0), DVec3::ZERO, tables)
                * pingpong_core::AIR_DRAG_PER_CD;
        }
        pingpong_core::profile::sample_curve(
            &self.profile.drag_speed_points,
            &self.profile.drag_speed_values,
            speed.max(0.0),
        )
    }
    #[func]
    fn drag_coefficient_at(&self, speed: f64, spin: Vector3) -> f64 {
        pingpong_core::aero_coefficients(
            DVec3::new(speed.max(0.0), 0.0, 0.0),
            to_core(spin),
            &self.profile,
        )
        .0
    }
    #[func]
    fn magnus_coefficient(&self, speed: f64, spin: Vector3) -> f64 {
        if let Some(tables) = &self.profile.aero_tables {
            return pingpong_core::magnus_cm(speed.max(0.0), to_core(spin), tables)
                * pingpong_core::AIR_MAGNUS_PER_CM;
        }
        let p = &self.profile;
        let mut c = p.magnus_coeff
            * pingpong_core::profile::sample_curve(
                &p.magnus_speed_points,
                &p.magnus_speed_values,
                speed.max(0.0),
            );
        if speed > 0.0001 {
            c *= (p.magnus_spin_ratio_knee / (to_core(spin).length() * 0.02 / speed).max(0.0001))
                .clamp(p.magnus_saturation_floor, 1.0);
        }
        c
    }
    #[func]
    fn rubber_restitution(&self, speed: f64, rubber: VarDictionary) -> f64 {
        let r = rubber_from_dict(&rubber);
        pingpong_core::rubber_normal_restitution(&r, speed.max(0.0), &self.profile)
    }
    #[func]
    fn table_coefficients(&self, speed: f64) -> Vector2 {
        let (e, mu) = pingpong_core::table_coefficients(speed, &self.profile);
        Vector2::new(e as f32, mu as f32)
    }
    #[func]
    fn table_bounce(&self, velocity: Vector3, spin: Vector3) -> VarDictionary {
        let (v, s) = pingpong_core::table_bounce(to_core(velocity), to_core(spin), &self.profile);
        dict! {"velocity" => to_godot(v),"spin" => to_godot(s),"impact_speed" => velocity.y.abs()}
    }
    #[func]
    fn rubber_contact(
        &self,
        normal: Vector3,
        incoming: Vector3,
        spin: Vector3,
        paddle_velocity: Vector3,
        rubber: VarDictionary,
    ) -> VarDictionary {
        let r = pingpong_core::rubber_contact_detailed(
            to_core(normal),
            to_core(incoming),
            to_core(spin),
            to_core(paddle_velocity),
            &rubber_from_dict(&rubber),
            &self.profile,
        );
        dict! {"valid" => r.valid,"velocity" => to_godot(r.velocity),"spin" => to_godot(r.spin),"normal_speed" => r.normal_speed,
        "tangential_speed" => r.tangential_speed,"normal_restitution" => r.normal_restitution,"lateral_restitution" => r.lateral_restitution,
        "friction" => r.friction,"contact_delta" => to_godot(r.contact_delta),"reached_frictional_limit" => r.reached_frictional_limit}
    }
    #[func]
    fn predict_intercept(
        &self,
        position: Vector3,
        velocity: Vector3,
        spin: Vector3,
        plane_x: f64,
        max_time: f64,
    ) -> VarDictionary {
        trajectory_bridge::prediction(pingpong_core::trajectory::predict_intercept(
            to_core(position),
            to_core(velocity),
            to_core(spin),
            plane_x,
            max_time,
            &self.profile,
        ))
    }
    #[func]
    fn predict_crossing(
        &self,
        position: Vector3,
        velocity: Vector3,
        spin: Vector3,
        plane_x: f64,
        max_time: f64,
    ) -> VarDictionary {
        trajectory_bridge::prediction(pingpong_core::trajectory::predict_crossing(
            to_core(position),
            to_core(velocity),
            to_core(spin),
            plane_x,
            max_time,
            &self.profile,
        ))
    }
    #[func]
    fn evaluate_first_bounce(
        &self,
        position: Vector3,
        velocity: Vector3,
        spin: Vector3,
        max_time: f64,
        sim_dt: f64,
    ) -> VarDictionary {
        trajectory_bridge::prediction(pingpong_core::trajectory::evaluate_first_bounce(
            to_core(position),
            to_core(velocity),
            to_core(spin),
            max_time,
            sim_dt,
            &self.profile,
        ))
    }
    #[func]
    fn return_window(
        &self,
        position: Vector3,
        velocity: Vector3,
        spin: Vector3,
        ai_bounces: i32,
        max_time: f64,
    ) -> Array<VarDictionary> {
        let mut output = Array::new();
        for s in pingpong_core::trajectory::return_window(
            to_core(position),
            to_core(velocity),
            to_core(spin),
            ai_bounces,
            max_time,
            &self.profile,
        ) {
            output.push(&trajectory_bridge::sample(&s));
        }
        output
    }
    #[func]
    fn find_shot(
        &self,
        position: Vector3,
        target: Vector3,
        spin: Vector3,
        max_speed: f64,
    ) -> VarDictionary {
        let r = pingpong_core::trajectory::find_shot(
            to_core(position),
            to_core(target),
            to_core(spin),
            max_speed,
            &self.profile,
        );
        dict! {"valid" => r.valid,"velocity" => to_godot(r.velocity),"spin" => to_godot(r.spin),"bounce" => to_godot(r.bounce),"score" => r.score}
    }
    #[func]
    fn find_serve_candidates(&self, position: Vector3, spin: Vector3) -> Array<VarDictionary> {
        let mut output = Array::new();
        for r in pingpong_core::trajectory::find_serve_candidates(
            to_core(position),
            to_core(spin),
            &self.profile,
        ) {
            output.push(&dict!{"valid" => r.valid,"velocity" => to_godot(r.velocity),"spin" => to_godot(r.spin),"bounces" => &trajectory_bridge::bounces(&r.bounces)});
        }
        output
    }
    #[func]
    fn evaluate_serve(&self, position: Vector3, velocity: Vector3, spin: Vector3) -> VarDictionary {
        trajectory_bridge::prediction(pingpong_core::trajectory::evaluate_serve(
            to_core(position),
            to_core(velocity),
            to_core(spin),
            &self.profile,
        ))
    }
    #[func]
    fn solve_stroke_limited(
        &self,
        contact: Vector3,
        incoming: Vector3,
        spin: Vector3,
        rubber: VarDictionary,
        max_bat_speed: f64,
    ) -> VarDictionary {
        let r = pingpong_core::trajectory::solve_stroke_limited(
            to_core(contact),
            to_core(incoming),
            to_core(spin),
            &rubber_from_dict(&rubber),
            &self.profile,
            max_bat_speed,
        );
        dict! {"score" => r.score,"elevation" => r.elevation,"yaw" => r.yaw,"speed" => r.speed,"front" => to_godot(r.front),"velocity" => to_godot(r.velocity)}
    }
    #[func]
    fn solve_stroke(
        &self,
        contact: Vector3,
        incoming: Vector3,
        spin: Vector3,
        rubber: VarDictionary,
    ) -> VarDictionary {
        let r = pingpong_core::trajectory::solve_stroke(
            to_core(contact),
            to_core(incoming),
            to_core(spin),
            &rubber_from_dict(&rubber),
            &self.profile,
        );
        dict! {"score" => r.score,"elevation" => r.elevation,"yaw" => r.yaw,"speed" => r.speed,"front" => to_godot(r.front),"velocity" => to_godot(r.velocity)}
    }
}
