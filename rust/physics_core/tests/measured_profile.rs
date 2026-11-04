use pingpong_core::{
    aero_coefficients, drag_cd, rubber_contact, rubber_normal_restitution, table_bounce,
    table_coefficients, DVec3, PhysicsProfile, AIR_DRAG_PER_CD, BALL_RADIUS,
};

fn measured() -> PhysicsProfile {
    PhysicsProfile::from_json(include_str!("../../../physics_profiles/measured-v5.json"))
        .expect("measured-v5.json must parse and validate")
}

#[test]
fn measured_profile_keeps_sony_high_speed_prior_and_scales_only_low_speed_drag() {
    let profile = measured();
    let sony = PhysicsProfile::from_json(include_str!(
        "../../../physics_profiles/measured-v1.json"
    ))
    .expect("Sony prior must parse and validate");
    assert_eq!(profile.profile_id, "measured-v5");
    let tables = profile.aero_tables.as_ref().expect("aero tables");
    let prior = sony.aero_tables.as_ref().unwrap();
    assert_eq!(tables.drag_rows.len(), 4);
    assert_eq!(tables.magnus_rows, prior.magnus_rows);
    for (row, source) in tables.drag_rows.iter().zip(&prior.drag_rows) {
        assert_eq!(row.speed, source.speed);
        assert_eq!(row.spin_points, source.spin_points);
        let factor = if row.speed <= 7.5 { 0.8 } else { 1.0 };
        for (cd, prior_cd) in row.cd_values.iter().zip(&source.cd_values) {
            assert!((cd - factor * prior_cd).abs() < 1e-12);
        }
    }
    // The operational high-speed range must use the original Sony curves,
    // including spin dependence and their tail, rather than v4's 1.55 scale.
    for speed in [12.5, 15.0, 17.5, 25.0, 30.0, 42.0] {
        for spin_ratio in [0.0, 0.35, 0.62, 0.95, 1.3, 2.0] {
            let spin = DVec3::Z * (spin_ratio * speed / BALL_RADIUS);
            let (drag, magnus) = aero_coefficients(DVec3::X * speed, spin, &profile);
            let (prior_drag, prior_magnus) = aero_coefficients(DVec3::X * speed, spin, &sony);
            assert!((drag - prior_drag).abs() < 1e-12);
            assert!((magnus - prior_magnus).abs() < 1e-12);
        }
    }
    // Independent zero-spin source anchors also check dimensionless CD -> k.
    let (high_drag, _) = aero_coefficients(DVec3::X * 15.0, DVec3::ZERO, &profile);
    assert!((high_drag - 0.47 * AIR_DRAG_PER_CD).abs() < 1e-12);
    let low_source_cd = 0.55 + (0.49 - 0.55) * ((6.0 - 2.5) / (7.5 - 2.5));
    let (low_drag, _) = aero_coefficients(DVec3::X * 6.0, DVec3::ZERO, &profile);
    assert!((low_drag - 0.8 * low_source_cd * AIR_DRAG_PER_CD).abs() < 1e-12);
    assert!(drag_cd(15.0, DVec3::Z * 900.0, tables) < drag_cd(15.0, DVec3::ZERO, tables));
}

#[test]
fn measured_table_uses_plastic_regression_in_km_h_and_holds_unmeasured_tail() {
    let profile = measured();
    // Figure 1's plastic/red regression uses velocity in km/h:
    // e = 1.0002 - 0.0058 * v_km_h. The engine receives m/s, hence v * 3.6.
    // Keep the published equation independent of the generated profile metadata
    // to catch wrong units, wrong material, or a shared generator mistake.
    let plastic_cor = |speed_m_s: f64| 1.0002 - 0.0058 * (speed_m_s * 3.6);
    for step in 20..=40 {
        let speed = step as f64 * 0.25;
        let (restitution, friction) = table_coefficients(speed, &profile);
        assert!((restitution - plastic_cor(speed)).abs() < 1e-12);
        assert!((friction - 0.25).abs() < 1e-12);
        let (outgoing, _) = table_bounce(-DVec3::Y * speed, DVec3::ZERO, &profile);
        assert!((outgoing.y / speed - plastic_cor(speed)).abs() < 1e-12);
    }
    assert!((table_coefficients(0.0, &profile).0 - 0.90).abs() < 1e-12);
    assert!((table_coefficients(2.0, &profile).0 - 0.92).abs() < 1e-12);
    for speed in [10.0, 12.5, 20.0, 30.0, 42.0] {
        assert!((table_coefficients(speed, &profile).0 - plastic_cor(10.0)).abs() < 1e-12);
    }
}

#[test]
fn measured_rubber_uses_each_fitted_linear_model_and_normal_spin_damping() {
    let profile = measured();
    for name in ["soft", "balanced", "hard"] {
        let rubber = profile.rubber_presets.get(name).expect("measured rubber");
        let slope = rubber.restitution_slope_per_m_s.expect("linear model");
        let damping = rubber.spin_damping.expect("normal spin damping");
        assert!(slope < 0.0 && damping < 1.0);
        for speed in [5.0, 7.5, 10.0] {
            let expected_cor = rubber.restitution_at_rest + slope * speed;
            let cor = rubber_normal_restitution(rubber, speed, &profile);
            assert!((cor - expected_cor).abs() < 1e-12);
            let (velocity_after, spin_after) = rubber_contact(
                -DVec3::X,
                DVec3::X * speed,
                DVec3::X * 100.0,
                DVec3::ZERO,
                rubber,
                &profile,
            );
            assert!((-velocity_after.x / speed - expected_cor).abs() < 1e-12);
            assert!((spin_after.x - damping * 100.0).abs() < 1e-9);
        }
    }
}
