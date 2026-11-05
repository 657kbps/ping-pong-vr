//! Real headset contact sequences: keep all physical impulses while separating
//! continuous wrist follow-throughs from a ball that has left and is hit again.
use glam::{DQuat, DVec3};
use pingpong_core::{ball::{BallKernel, BallState, PaddleMotion}, PhysicsProfile};
use serde_json::Value;

fn vector(v: &Value) -> DVec3 {
    DVec3::new(v[0].as_f64().unwrap(), v[1].as_f64().unwrap(), v[2].as_f64().unwrap())
}
fn rotation(v: &Value) -> DQuat {
    DQuat::from_xyzw(v[0].as_f64().unwrap(), v[1].as_f64().unwrap(),
        v[2].as_f64().unwrap(), v[3].as_f64().unwrap()).normalize()
}

#[test]
fn pico_continuous_strokes_and_true_double_hits() {
    let fixture: Value = serde_json::from_str(include_str!("../../../tests/fixtures/pico_continuous_contacts.json")).unwrap();
    let profile: PhysicsProfile = serde_json::from_value(fixture["profile"].clone()).unwrap();
    for group in fixture["groups"].as_array().unwrap() {
        let name = group["name"].as_str().unwrap();
        let mut kernel = BallKernel::default();
        let mut physical = 0;
        let mut strokes = 0;
        let mut expected_physical = 0;
        for tick in group["ticks"].as_array().unwrap() {
            let input = &tick["ball"];
            let mut state = BallState { position: vector(&input["position"]),
                velocity: vector(&input["velocity"]), spin: vector(&input["spin"]) };
            let paddles: Vec<_> = tick["paddles"].as_array().unwrap().iter().map(|p| PaddleMotion {
                id: p["id"].as_u64().unwrap(), origin: vector(&p["origin"]),
                end_origin: vector(&p["end_origin"]), rotation: rotation(&p["rotation"]),
                end_rotation: rotation(&p["end_rotation"]), velocity: vector(&p["velocity"]),
                angular_velocity: vector(&p["angular_velocity"]), center_of_mass: vector(&p["center_of_mass"]),
                front: serde_json::from_value(p["front"].clone()).unwrap(),
                back: serde_json::from_value(p["back"].clone()).unwrap(), enabled: true,
            }).collect();
            let events = kernel.step(&mut state, 1.0 / 180.0, 1.0, &profile, &paddles, |_, _, _| None);
            let expected: Vec<_> = tick["events"].as_array().unwrap().iter().filter(|e| e["kind"] == "paddle").collect();
            let actual: Vec<_> = events.iter().filter(|e| e.kind == "paddle").collect();
            assert_eq!(actual.len(), expected.len(), "{name}: physical impulses at {}", tick["time"]);
            for (event, recorded) in actual.iter().zip(expected.iter()) {
                assert!((event.outgoing.velocity - vector(&recorded["velocity"])).length() < 0.002,
                    "{name}: retain measured physical response");
                physical += 1;
                strokes += usize::from(event.new_stroke);
            }
            expected_physical += expected.len();
        }
        assert!(expected_physical >= 2, "fixture must exercise repeated contact");
        assert_eq!(physical, expected_physical, "{name}: no physical ghost window");
        assert_eq!(strokes, if group["separate"].as_bool().unwrap() { physical } else { 1 },
            "{name}: geometric scoring stroke grouping");
    }
}
