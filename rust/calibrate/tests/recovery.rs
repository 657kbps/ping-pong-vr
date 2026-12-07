use pingpong_calibrate::{fit, read_measurements, strict_profile, synthetic, FitOptions};
use pingpong_core::PhysicsProfile;

fn truth() -> PhysicsProfile {
    let mut p = PhysicsProfile::default();
    p.profile_id = "SYNTHETIC-ground-truth-v1".into();
    p.drag_speed_values = vec![0.145, 0.136, 0.131, 0.129, 0.124];
    p.magnus_speed_values = vec![1.04, 1.08, 0.96, 0.91, 0.88];
    p.magnus_coeff = 0.0025;
    p.magnus_spin_ratio_knee = 0.39;
    p.magnus_saturation_floor = 0.75;
    p.spin_decay = 0.18;
    p.table_restitution = 0.88;
    p.table_friction = 0.30;
    p.rubber_speed_decay = 14.0;
    p.rubber_presets.retain(|name, _| name == "balanced");
    let r = p.rubber_presets.get_mut("balanced").unwrap();
    r.restitution_at_rest = 0.85;
    r.restitution_at_speed = 0.71;
    r.friction = 0.89;
    r.lateral_restitution = 0.63;
    r.throw_coefficient = 1.08;
    p
}
fn assert_close(a: f64, b: f64, tolerance: f64) {
    assert!(
        (a - b).abs() < tolerance,
        "{a} != {b} (tolerance {tolerance})"
    );
}

#[test]
fn recovers_all_parameters_from_diverse_synthetic_measurements() {
    let expected = truth();
    let data = synthetic(&expected);
    let mut initial = PhysicsProfile::default();
    initial.rubber_presets.retain(|name, _| name == "balanced");
    let (actual, d) = fit(
        &initial,
        &data,
        &FitOptions {
            max_iterations: 160,
            ..Default::default()
        },
    )
    .unwrap();
    assert!(d.final_objective < 1e-5, "{d:?}");
    for (a, b) in actual
        .drag_speed_values
        .iter()
        .zip(&expected.drag_speed_values)
    {
        assert_close(*a, *b, 2e-5);
    }
    for (a, b) in actual
        .magnus_speed_values
        .iter()
        .zip(&expected.magnus_speed_values)
    {
        assert_close(*a, *b, 2e-4);
    }
    assert_close(actual.magnus_coeff, expected.magnus_coeff, 2e-6);
    assert_close(
        actual.magnus_spin_ratio_knee,
        expected.magnus_spin_ratio_knee,
        2e-4,
    );
    assert_close(
        actual.magnus_saturation_floor,
        expected.magnus_saturation_floor,
        2e-4,
    );
    assert_close(actual.spin_decay, expected.spin_decay, 2e-5);
    assert_close(actual.table_restitution, expected.table_restitution, 2e-5);
    assert_close(actual.table_friction, expected.table_friction, 2e-5);
    assert_close(actual.rubber_speed_decay, expected.rubber_speed_decay, 2e-3);
    let a = &actual.rubber_presets["balanced"];
    let b = &expected.rubber_presets["balanced"];
    for (a, b) in [
        (a.restitution_at_rest, b.restitution_at_rest),
        (a.restitution_at_speed, b.restitution_at_speed),
        (a.friction, b.friction),
        (a.lateral_restitution, b.lateral_restitution),
        (a.throw_coefficient, b.throw_coefficient),
    ] {
        assert_close(a, b, 2e-4);
    }
}

#[test]
fn robust_loss_limits_isolated_tracking_outlier() {
    let expected = truth();
    let mut data = synthetic(&expected);
    data.contacts.clear();
    // A single corrupt tracked position should not dictate the drag curve.
    data.trajectories[3].samples[3].position[0] += 0.5;
    let (actual, d) = fit(
        &PhysicsProfile::default(),
        &data,
        &FitOptions {
            groups: vec!["drag".into(), "magnus".into(), "spin".into()],
            max_iterations: 130,
            ..Default::default()
        },
    )
    .unwrap();
    assert!(d.outlier_residual_count > 0);
    assert!(d.final_objective < d.initial_objective);
    for (a, b) in actual
        .drag_speed_values
        .iter()
        .zip(&expected.drag_speed_values)
    {
        assert_close(*a, *b, 0.003);
    }
}

#[test]
fn telemetry_envelope_and_strict_validation() {
    let text = r#"{"schema_version":1,"event":"session","data":{"provenance":"SYNTHETIC telemetry parser fixture"}}
{"schema_version":1,"event":"trajectory_sample","data":{"trajectory_id":"flight-1","t":0.0,"position":[0,1,0],"velocity":[2,1,0],"spin":[0,0,0]}}
{"schema_version":1,"event":"physics_timing_distribution","data":{"p95_us":200}}
{"schema_version":1,"event":"trajectory_sample","data":{"trajectory_id":"flight-1","t":0.1,"position":[0.2,1.05,0],"velocity":[1.9,0,0],"spin":[0,0,0]}}
{"schema_version":1,"event":"table_bounced","data":{"velocity_in":[1,-1,0],"spin_in":[0,0,0],"velocity_out":[0.8,0.9,0],"spin_out":[0,0,0],"runtime_note":"ignored"}}"#;
    let m = read_measurements(text).unwrap();
    assert_eq!(m.trajectories.len(), 1);
    assert_eq!(m.contacts.len(), 1);
    assert!(read_measurements(&text.replace("\"t\":0.1", "\"t\":0.0")).is_err());
    assert!(strict_profile("{}").is_err());
    let mut value = serde_json::to_value(PhysicsProfile::default()).unwrap();
    value["drag_speed_values"] = serde_json::json!([0.2]);
    assert!(strict_profile(&value.to_string()).is_err());
}

#[test]
fn insufficient_experiments_report_unidentifiable_parameters() {
    let p = PhysicsProfile::default();
    let mut data = synthetic(&p);
    data.contacts.clear();
    data.trajectories.retain(|t| t.id.ends_with("-0"));
    let (_, d) = fit(
        &p,
        &data,
        &FitOptions {
            groups: vec!["magnus".into()],
            max_iterations: 2,
            ..Default::default()
        },
    )
    .unwrap();
    assert!(d
        .warnings
        .iter()
        .any(|w| w.contains("no measurable sensitivity")));
}

#[test]
fn checked_in_assets_match_core_defaults_and_synthetic_generator() {
    let baseline =
        strict_profile(include_str!("../../../physics_profiles/baseline-v1.json")).unwrap();
    let mut expected = PhysicsProfile::default();
    expected.profile_id = "baseline-v1".into();
    assert_eq!(baseline, expected);
    let truth = strict_profile(include_str!(
        "../../../physics_profiles/examples/synthetic-truth-v1.json"
    ))
    .unwrap();
    let example = read_measurements(include_str!(
        "../../../physics_profiles/examples/synthetic-measurements-v1.json"
    ))
    .unwrap();
    let evaluation =
        pingpong_calibrate::evaluate(&truth, &example, &FitOptions::default()).unwrap();
    assert!(evaluation.robust_objective < 1e-15, "{evaluation:?}");
    assert_eq!(example.trajectories.len(), 48);
    assert_eq!(example.contacts.len(), 36);
    let mut json = serde_json::to_value(&baseline).unwrap();
    json.as_object_mut().unwrap().remove("rubber_presets");
    assert!(strict_profile(&json.to_string()).is_ok());
    json["typo_parameter"] = serde_json::json!(1);
    assert!(strict_profile(&json.to_string()).is_err());
}

#[test]
fn rubber_coupled_bounds_remain_valid_during_fitting() {
    let mut initial = truth();
    let rubber = initial.rubber_presets.get_mut("balanced").unwrap();
    rubber.restitution_at_rest = 0.70;
    rubber.restitution_at_speed = 0.70;
    let mut observations = synthetic(&truth());
    observations.trajectories.clear();
    let (profile, _) = fit(
        &initial,
        &observations,
        &FitOptions {
            groups: vec!["rubber".into()],
            max_iterations: 100,
            ..Default::default()
        },
    )
    .unwrap();
    profile.validate().unwrap();
    assert!(
        profile.rubber_presets["balanced"].restitution_at_speed
            <= profile.rubber_presets["balanced"].restitution_at_rest
    );
}

#[test]
fn recovers_table_restitution_and_friction_curves_against_normal_impact_speed() {
    let mut value = serde_json::to_value(PhysicsProfile::default()).unwrap();
    value["table_speed_points"] = serde_json::json!([0.0, 1.0, 4.0, 10.0]);
    value["table_restitution_values"] = serde_json::json!([0.93, 0.91, 0.88, 0.85]);
    value["table_friction_values"] = serde_json::json!([0.20, 0.23, 0.28, 0.36]);
    let expected: PhysicsProfile = serde_json::from_value(value.clone()).unwrap();
    expected.validate().unwrap();
    let mut data = synthetic(&expected);
    data.trajectories.clear();
    data.contacts.retain(|c| c.kind == "table");
    value["table_restitution_values"] = serde_json::json!([0.915, 0.915, 0.915, 0.915]);
    value["table_friction_values"] = serde_json::json!([0.25, 0.25, 0.25, 0.25]);
    let initial: PhysicsProfile = serde_json::from_value(value).unwrap();
    let (actual, diagnostics) = fit(
        &initial,
        &data,
        &FitOptions {
            groups: vec!["table".into()],
            ..Default::default()
        },
    )
    .unwrap();
    assert!(diagnostics.final_objective < 1e-10, "{diagnostics:?}");
    let actual = serde_json::to_value(actual).unwrap();
    let expected = serde_json::to_value(expected).unwrap();
    for field in ["table_restitution_values", "table_friction_values"] {
        for (a, b) in actual[field]
            .as_array()
            .unwrap()
            .iter()
            .zip(expected[field].as_array().unwrap())
        {
            assert_close(a.as_f64().unwrap(), b.as_f64().unwrap(), 1e-5);
        }
    }
    assert!(diagnostics
        .parameters
        .iter()
        .all(|p| p.name.starts_with("table_") && p.name.contains('[')));
}

#[test]
fn invalid_options_and_unknown_rubber_are_errors() {
    let p = PhysicsProfile::default();
    let mut data = synthetic(&p);
    data.contacts
        .iter_mut()
        .filter(|c| c.kind == "table")
        .for_each(|c| c.rubber = Some(String::new()));
    assert!(fit(&p, &data, &FitOptions::default()).is_ok());
    assert!(fit(
        &p,
        &data,
        &FitOptions {
            position_sigma: 0.0,
            ..Default::default()
        }
    )
    .is_err());
    data.contacts
        .iter_mut()
        .find(|c| c.kind == "rubber")
        .unwrap()
        .rubber = Some("absent".into());
    assert!(fit(&p, &data, &FitOptions::default()).is_err());
}
