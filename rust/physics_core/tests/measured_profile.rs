use pingpong_core::{
    aero_coefficients, rubber_contact, table_coefficients, PhysicsProfile, RubberProfile,
    AIR_DRAG_PER_CD,
};
use pingpong_core::DVec3;

fn measured() -> PhysicsProfile {
    PhysicsProfile::from_json(include_str!("../../../physics_profiles/measured-v4.json"))
        .expect("measured-v4.json must parse and validate")
}

#[test]
fn measured_profile_uses_sony_aero_tables() {
    let profile = measured();
    assert_eq!(profile.profile_id, "measured-v4");
    let tables = profile.aero_tables.as_ref().expect("aero tables");
    assert_eq!(tables.drag_rows.len(), 4);
    assert_eq!(tables.magnus_rows.len(), 6);

    let (drag_zero, _) = aero_coefficients(DVec3::new(15.0, 0.0, 0.0), DVec3::ZERO, &profile);
    assert!((drag_zero - 0.7285 * AIR_DRAG_PER_CD).abs() < 1.0e-12);
    let (drag_low, _) = aero_coefficients(DVec3::new(6.0, 0.0, 0.0), DVec3::ZERO, &profile);
    assert!((drag_low - 0.3556 * AIR_DRAG_PER_CD).abs() < 1.0e-12);

    let (drag_trough, _) = aero_coefficients(
        DVec3::new(15.0, 0.0, 0.0),
        DVec3::new(0.0, 0.0, 900.0),
        &profile,
    );
    assert!(drag_trough < drag_zero, "high spin-ratio must enter the measured drag trough");

    let (_, magnus) = aero_coefficients(
        DVec3::new(10.0, 0.0, 0.0),
        DVec3::new(0.0, 0.0, 300.0),
        &profile,
    );
    assert!(magnus.is_finite() && magnus > 0.0);
}

#[test]
fn measured_profile_has_speed_dependent_table_contact() {
    let profile = measured();
    let (slow, _) = table_coefficients(2.0, &profile);
    let (fast, _) = table_coefficients(20.0, &profile);
    assert!((slow - 0.920).abs() < 1.0e-12);
    assert!((fast - 0.850).abs() < 1.0e-12);
    assert!(fast < slow);
}

#[test]
fn measured_rubber_uses_linear_restitution_and_spin_damping() {
    let profile = measured();
    let balanced = profile.rubber_presets.get("balanced").expect("balanced");
    assert!((balanced.restitution_at_rest - 0.870).abs() < 1.0e-12);
    assert!((balanced.restitution_slope_per_m_s.unwrap() + 0.0185).abs() < 1.0e-12);

    let low = RubberProfile {
        name: "TEST".into(),
        restitution_at_rest: 0.86,
        restitution_at_speed: 0.60,
        restitution_slope_per_m_s: Some(-0.02),
        spin_damping: Some(0.805),
        ..balanced.clone()
    };
    let contact_low = rubber_contact(
        -DVec3::X,
        DVec3::new(5.0, 0.0, 0.0),
        DVec3::ZERO,
        DVec3::ZERO,
        &low,
        &profile,
    );
    let contact_high = rubber_contact(
        -DVec3::X,
        DVec3::new(10.0, 0.0, 0.0),
        DVec3::ZERO,
        DVec3::ZERO,
        &low,
        &profile,
    );
    assert!(contact_high.0.x < contact_low.0.x);

    let (_, spin_after) = rubber_contact(
        DVec3::X,
        DVec3::new(-5.0, 0.0, 0.0),
        DVec3::new(100.0, 0.0, 0.0),
        DVec3::ZERO,
        &low,
        &profile,
    );
    assert!((spin_after.x - 80.5).abs() < 1.0e-9);
}
