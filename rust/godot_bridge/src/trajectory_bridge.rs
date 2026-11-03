//! Conversion is kept outside the single #[godot_api] impl for PingPongPhysics.
use crate::to_godot;
use godot::prelude::*;
use pingpong_core::trajectory::{Bounce, Prediction, Sample};
pub(crate) fn sample(s: &Sample) -> VarDictionary {
    dict! {"position" => to_godot(s.position),"velocity" => to_godot(s.velocity),"spin" => to_godot(s.spin),"time" => s.time}
}
pub(crate) fn bounce(b: &Bounce) -> VarDictionary {
    dict! {"position" => to_godot(b.position),"side" => b.side,"time" => b.time,"velocity" => to_godot(b.velocity)}
}
pub(crate) fn bounces(values: &[Bounce]) -> Array<VarDictionary> {
    let mut result = Array::new();
    for b in values {
        result.push(&bounce(b));
    }
    result
}
pub(crate) fn prediction(r: Prediction) -> VarDictionary {
    let mut d = sample(&r.state);
    d.set("valid", r.valid);
    d.set("reason", r.reason);
    d.set("net_hit", r.net_hit);
    d.set("net_clearance", r.net_clearance);
    d.set("side", r.side);
    d.set("bounces", &bounces(&r.bounces));
    if let Some(b) = r.bounces.first() {
        d.set("bounce", &bounce(b));
    }
    d
}
