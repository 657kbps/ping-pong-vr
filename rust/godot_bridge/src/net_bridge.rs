//! Separate class keeps soft-net bindings independent of the ball/kernel APIs.
use glam::DVec3;
use godot::classes::{IRefCounted, RefCounted};
use godot::prelude::*;
use pingpong_core::net::{self, SoftNet};

fn core(v: Vector3) -> DVec3 {
    DVec3::new(v.x as f64, v.y as f64, v.z as f64)
}
fn godot(v: DVec3) -> Vector3 {
    Vector3::new(v.x as f32, v.y as f32, v.z as f32)
}
fn packed(values: &[DVec3; net::PARTICLE_COUNT]) -> PackedVector3Array {
    let values: [Vector3; net::PARTICLE_COUNT] = std::array::from_fn(|i| godot(values[i]));
    PackedVector3Array::from(&values[..])
}

#[derive(GodotClass)]
#[class(base=RefCounted)]
pub struct RustSoftNet {
    pub(crate) solver: SoftNet,
    pub(crate) support_transform: Transform3D,
    base: Base<RefCounted>,
}

#[godot_api]
impl IRefCounted for RustSoftNet {
    fn init(base: Base<RefCounted>) -> Self {
        Self {
            solver: SoftNet::default(),
            support_transform: Transform3D::IDENTITY,
            base,
        }
    }
}

#[godot_api]
impl RustSoftNet {
    #[func]
    fn reset(&mut self) {
        self.solver.reset();
    }

    #[func]
    fn set_support_transform(&mut self, transform: Transform3D) {
        self.support_transform = transform;
    }

    #[func]
    fn step(&mut self, dt: f64) -> Vector2 {
        let metrics = self.solver.step(dt);
        Vector2::new(
            metrics.max_step_squared as f32,
            metrics.max_speed_squared as f32,
        )
    }

    #[func]
    fn positions(&self) -> PackedVector3Array {
        packed(&self.solver.positions)
    }
    #[func]
    fn previous(&self) -> PackedVector3Array {
        packed(&self.solver.previous)
    }
    #[func]
    fn velocities(&self) -> PackedVector3Array {
        packed(&self.solver.velocities)
    }
    #[func]
    fn rest_positions(&self) -> PackedVector3Array {
        packed(&self.solver.rest_positions)
    }
    #[func]
    fn inverse_mass(&self) -> PackedFloat32Array {
        let values: [f32; net::PARTICLE_COUNT] =
            std::array::from_fn(|i| self.solver.inverse_mass[i] as f32);
        PackedFloat32Array::from(&values[..])
    }

    /// Debug compatibility only. Production never exports/imports particle arrays.
    #[func]
    fn import_state(
        &mut self,
        positions: PackedVector3Array,
        previous: PackedVector3Array,
        velocities: PackedVector3Array,
        rest: PackedVector3Array,
        masses: PackedFloat32Array,
    ) -> bool {
        let count = net::PARTICLE_COUNT;
        if positions.len() != count
            || previous.len() != count
            || velocities.len() != count
            || rest.len() != count
            || masses.len() != count
        {
            return false;
        }
        let mut changed = false;
        for i in 0..count {
            changed |= self.solver.positions[i] != core(positions[i])
                || self.solver.velocities[i] != core(velocities[i])
                || self.solver.rest_positions[i] != core(rest[i])
                || self.solver.inverse_mass[i] != masses[i] as f64;
            self.solver.positions[i] = core(positions[i]);
            self.solver.previous[i] = core(previous[i]);
            self.solver.velocities[i] = core(velocities[i]);
            self.solver.rest_positions[i] = core(rest[i]);
            self.solver.inverse_mass[i] = masses[i] as f64;
        }
        if changed { self.solver.refresh_mass_shares(); }
        true
    }

    #[func]
    fn sample_position(&self, y: f64, z: f64) -> Vector3 {
        godot(self.solver.sample_position(y, z))
    }
    #[func]
    fn sample_velocity(&self, y: f64, z: f64) -> Vector3 {
        godot(self.solver.sample_velocity(y, z))
    }
    #[func]
    fn surface_normal(&self, y: f64, z: f64, side: f64) -> Vector3 {
        godot(self.solver.surface_normal(y, z, side))
    }
    #[func]
    fn apply_patch_impulse(&mut self, y: f64, z: f64, impulse: Vector3) {
        self.solver.apply_patch_impulse(y, z, core(impulse));
    }
    #[func]
    fn deform_patch(&mut self, y: f64, z: f64, direction: Vector3, depth: f64) {
        self.solver.deform_patch(y, z, core(direction), depth);
    }
    #[func]
    fn paddle_contact(&mut self, center: Vector3, velocity: Vector3) -> bool {
        self.solver.paddle_contact(core(center), core(velocity))
    }

    #[func]
    fn resolve_ball(
        &mut self,
        previous: Vector3,
        current: Vector3,
        velocity: Vector3,
        spin: Vector3,
        mass: f64,
    ) -> VarDictionary {
        let c = self.solver.resolve_ball(
            core(previous),
            core(current),
            core(velocity),
            core(spin),
            mass,
        );
        let mut result = VarDictionary::new();
        result.set("position", godot(c.position));
        result.set("velocity", godot(c.velocity));
        result.set("spin", godot(c.spin));
        result.set("contact_position", godot(c.contact_position));
        result.set("impact_speed", c.impact_speed);
        result.set("touched", c.touched);
        result
    }

    /// One packed-byte allocation per rendered update, no per-pixel Godot calls.
    #[func]
    fn displacement_bytes(&self) -> PackedByteArray {
        let mut bytes = [0_u8; net::PARTICLE_COUNT * 4];
        self.solver.write_displacement_rgba(&mut bytes);
        PackedByteArray::from(&bytes[..])
    }
}
