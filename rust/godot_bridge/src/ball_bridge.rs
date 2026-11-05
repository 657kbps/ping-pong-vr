use crate::net_bridge::RustSoftNet;
use crate::{to_core, to_godot};
use glam::{DQuat, DVec3};
use godot::prelude::*;
use pingpong_core::ball::{BallKernel, BallState, Contact, PaddleMotion};
use pingpong_core::{PhysicsProfile, RubberProfile};

#[derive(GodotClass)]
#[class(base=RefCounted)]
pub struct RustBallKernel {
    solver: BallKernel,
    profile: PhysicsProfile,
    profile_json: GString,
    base: Base<RefCounted>,
}
#[godot_api]
impl IRefCounted for RustBallKernel {
    fn init(base: Base<RefCounted>) -> Self {
        Self {
            solver: BallKernel::default(),
            profile: PhysicsProfile::default(),
            profile_json: GString::new(),
            base,
        }
    }
}
fn vec(d: &VarDictionary, k: &str, default: Vector3) -> Vector3 {
    d.get(k).and_then(|v| v.try_to().ok()).unwrap_or(default)
}
fn quat(d: &VarDictionary, k: &str) -> DQuat {
    let q: Quaternion = d
        .get(k)
        .and_then(|v| v.try_to().ok())
        .unwrap_or(Quaternion::IDENTITY);
    DQuat::from_xyzw(q.x as f64, q.y as f64, q.z as f64, q.w as f64).normalize()
}
fn rubber(d: &VarDictionary, k: &str) -> RubberProfile {
    let Some(dict) = d.get(k).and_then(|v| v.try_to::<VarDictionary>().ok()) else {
        return RubberProfile::default();
    };
    let value = |key: &str, default: f64| {
        dict.get(key)
            .and_then(|v| v.try_to::<f64>().ok())
            .unwrap_or(default)
    };
    let default = RubberProfile::default();
    RubberProfile {
        name: dict
            .get("name")
            .map(|v| v.to::<GString>().to_string())
            .unwrap_or_else(|| default.name.clone()),
        restitution_at_rest: value("restitution_at_rest", default.restitution_at_rest),
        restitution_at_speed: value("restitution_at_speed", default.restitution_at_speed),
        friction: value("friction", default.friction),
        lateral_restitution: value("lateral_restitution", default.lateral_restitution),
        throw_coefficient: value("throw_coefficient", default.throw_coefficient),
        restitution_slope_per_m_s: dict
            .get("restitution_slope_per_m_s")
            .and_then(|v| v.try_to::<f64>().ok()),
        spin_damping: dict
            .get("spin_damping")
            .and_then(|v| v.try_to::<f64>().ok()),
    }
}
fn event_dictionary(e: &Contact) -> VarDictionary {
    dict! {"kind" =>e.kind,"paddle_id" =>e.paddle_id as i64,"position" =>to_godot(e.position),
    "normal" =>to_godot(e.normal),"time" =>e.time,"incoming_velocity" =>to_godot(e.incoming.velocity),
    "incoming_spin" =>to_godot(e.incoming.spin),"incoming_position" =>to_godot(e.incoming.position),
    "outgoing_position" =>to_godot(e.outgoing.position),"velocity" =>to_godot(e.outgoing.velocity),
    "spin" =>to_godot(e.outgoing.spin),"paddle_velocity" =>to_godot(e.paddle_velocity),"rubber" =>e.rubber,
    "new_stroke" =>e.new_stroke}
}
#[godot_api]
impl RustBallKernel {
    #[func]
    fn reset(&mut self) {
        self.solver.reset();
    }
    #[func]
    fn set_collision_capture(&mut self, enabled: bool) {
        self.solver.capture_collisions = enabled;
    }
    #[func]
    fn flight_velocity(
        &mut self,
        velocity: Vector3,
        spin: Vector3,
        dt: f64,
        gravity_scale: f64,
        profile_json: GString,
    ) -> VarDictionary {
        if let Ok(profile) = serde_json::from_str::<PhysicsProfile>(&profile_json.to_string()) {
            if profile.validate().is_ok() {
                self.profile = profile;
            }
        }
        let mut v = to_core(velocity);
        let mut w = to_core(spin);
        let mut remaining = dt.clamp(0.0, 0.1);
        while remaining > 1.0e-10 {
            let h = remaining.min(0.001);
            v += (pingpong_core::air_acceleration(v, w, &self.profile)
                + DVec3::Y * 9.80665 * (1.0 - gravity_scale))
                * h;
            w *= (-self.profile.spin_decay * h).exp();
            remaining -= h;
        }
        dict! {"velocity" =>to_godot(v.clamp_length_max(42.0)),"spin" =>to_godot(w.clamp_length_max(pingpong_core::BALL_MAX_SPIN))}
    }
    /// One FFI call advances the whole tick and couples every 1ms substep to native cloth.
    #[func]
    fn step_ball(
        &mut self,
        position: Vector3,
        velocity: Vector3,
        spin: Vector3,
        dt: f64,
        gravity_scale: f64,
        profile_json: GString,
        paddle_data: Array<VarDictionary>,
        nets: Array<Variant>,
        net_transforms: Array<Transform3D>,
    ) -> VarDictionary {
        if profile_json != self.profile_json {
            let Ok(profile) = serde_json::from_str::<PhysicsProfile>(&profile_json.to_string())
            else {
                return dict! {"valid" =>false};
            };
            if profile.validate().is_err() {
                return dict! {"valid" =>false};
            }
            self.profile = profile;
            self.profile_json = profile_json;
        }
        let profile = &self.profile;
        let mut state = BallState {
            position: to_core(position),
            velocity: to_core(velocity),
            spin: to_core(spin),
        };
        let paddles: Vec<_> = paddle_data
            .iter_shared()
            .map(|d| PaddleMotion {
                id: d.get("id").map(|v| v.to::<i64>() as u64).unwrap_or(0),
                origin: to_core(vec(&d, "origin", Vector3::ZERO)),
                end_origin: to_core(vec(&d, "end_origin", Vector3::ZERO)),
                rotation: quat(&d, "rotation"),
                end_rotation: quat(&d, "end_rotation"),
                velocity: to_core(vec(&d, "velocity", Vector3::ZERO)),
                angular_velocity: to_core(vec(&d, "angular_velocity", Vector3::ZERO)),
                center_of_mass: to_core(vec(&d, "center_of_mass", Vector3::ZERO)),
                front: rubber(&d, "front"),
                back: rubber(&d, "back"),
                enabled: true,
            })
            .collect();
        let mut net_events: Array<VarDictionary> = Array::new();
        let kernel_time_start = self.solver.time;
        let events=self.solver.step(&mut state,dt,gravity_scale,&profile,&paddles,|previous,state,time| {
            for (i,net_value) in nets.iter_shared().enumerate() {
                let Ok(mut net)=net_value.try_to::<Gd<RustSoftNet>>() else {continue;};
                let transform=net_transforms.get(i).unwrap_or(Transform3D::IDENTITY);
                let inverse=transform.affine_inverse();
                let mut guard=net.bind_mut();
                let r=guard.solver.resolve_ball(to_core(inverse*to_godot(previous)),to_core(inverse*to_godot(state.position)),
                    to_core(inverse.basis*to_godot(state.velocity)),to_core(inverse.basis*to_godot(state.spin)),0.0027);
                if r.touched {
                    let incoming=*state;
                    state.position=to_core(transform*to_godot(r.position));
                    state.velocity=to_core(transform.basis*to_godot(r.velocity));
                    state.spin=to_core(transform.basis*to_godot(r.spin));
                    let point=to_core(transform*to_godot(r.contact_position));
                    net_events.push(&dict!{"index" =>i as i64,"position" =>to_godot(point),"speed" =>r.impact_speed});
                    return Some(Contact{kind:"net",paddle_id:0,position:point,normal:(state.position-point).normalize_or_zero(),time,incoming,outgoing:*state,paddle_velocity:DVec3::ZERO,rubber:false,new_stroke:false});
                }
            }
            None
        });
        let mut output: Array<VarDictionary> = Array::new();
        for e in events {
            output.push(&event_dictionary(&e));
        }
        let mut result = dict! {"valid" =>true,"position" =>to_godot(state.position),"velocity" =>to_godot(state.velocity),"spin" =>to_godot(state.spin),"events" => &output,"net_events" => &net_events};
        if self.solver.capture_collisions {
            let mut diagnostics: Array<VarDictionary> = Array::new();
            for d in &self.solver.collision_diagnostics {
                diagnostics.push(&dict! {"paddle_id" =>d.paddle_id as i64,
                    "episode_at_start" =>d.episode_at_start,"cooldown_at_start_s" =>d.cooldown_at_start,
                    "episode_skip_substeps" =>d.episode_skips as i64,"cooldown_skip_substeps" =>d.cooldown_skips as i64,
                    "sweeps" =>d.sweeps as i64,"blade_candidates" =>d.blade_candidates as i64,
                    "handle_candidates" =>d.handle_candidates as i64,"separating_candidates" =>d.separating_candidates as i64});
            }
            result.set("collision_diagnostics", &diagnostics);
            result.set("kernel_time_start", kernel_time_start);
        }
        result
    }
}
