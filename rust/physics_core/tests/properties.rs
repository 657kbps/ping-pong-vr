use pingpong_core::ball::{self, BallKernel, BallState};
use pingpong_core::*;
use proptest::prelude::*;
fn energy(v: DVec3, s: DVec3) -> f64 {
    0.5 * BALL_MASS * v.length_squared() + 0.5 * BALL_INERTIA * s.length_squared()
}
proptest! {
    #![proptest_config(ProptestConfig::with_cases(128))]
    #[test]
    fn passive_table_is_finite_bounded_and_dissipative(x in -20.0f64..20.0,y in -25.0f64..-0.01,z in -20.0f64..20.0,
        sx in -500.0f64..500.0,sy in -500.0f64..500.0,sz in -500.0f64..500.0) {
        let v=DVec3::new(x,y,z);let s=DVec3::new(sx,sy,sz);
        let (out,spin)=table_bounce(v,s,&PhysicsProfile::default());
        prop_assert!(out.is_finite() && spin.is_finite());
        prop_assert!(out.length()<=BALL_MAX_SPEED+1e-9 && spin.length()<=BALL_MAX_SPIN+1e-9);
        prop_assert!(out.y>=0.0);prop_assert!(energy(out,spin)<=energy(v,s)+1e-10);
    }
    #[test]
    fn passive_rubber_is_finite_bounded_and_dissipative(speed in 0.03f64..30.0,y in -15.0f64..15.0,z in -15.0f64..15.0,
        sx in -300.0f64..300.0,sy in -300.0f64..300.0,sz in -300.0f64..300.0) {
        let v=DVec3::new(-speed,y,z);let s=DVec3::new(sx,sy,sz);
        let r=rubber_contact_detailed(DVec3::X,v,s,DVec3::ZERO,&RubberProfile::default(),&PhysicsProfile::default());
        prop_assert!(r.valid && r.velocity.is_finite() && r.spin.is_finite());
        prop_assert!(r.velocity.length()<=BALL_MAX_SPEED+1e-9 && r.spin.length()<=BALL_MAX_SPIN+1e-9);
        prop_assert!(energy(r.velocity,r.spin)<=energy(v,s)+1e-10);
    }
    #[test]
    fn extreme_downward_sweeps_hit_finite_table(x in -1.2f64..1.2,z in -0.6f64..0.6,height in 0.8f64..5.0) {
        let hit=ball::sweep_table(DVec3::new(x,height,z),DVec3::new(x,0.5,z)).unwrap();
        prop_assert!(hit.fraction.is_finite() && (0.0..=1.0).contains(&hit.fraction));
        prop_assert!(ball::is_table_top(&hit));prop_assert!((hit.point.y-TABLE_TOP).abs()<1e-6);
    }
    #[test]
    fn high_speed_live_ball_cannot_tunnel_through_table(x in -1.2f64..1.2,z in -0.6f64..0.6,speed in 20.0f64..42.0) {
        let mut s=BallState{position:DVec3::new(x,0.80,z),velocity:DVec3::new(0.0,-speed,0.0),spin:DVec3::ZERO};
        let mut k=BallKernel::default();let events=k.step(&mut s,1.0/60.0,1.0,&PhysicsProfile::default(),&[],|_,_,_|None);
        prop_assert!(events.iter().any(|e|e.kind=="table"));
        prop_assert!(s.position.is_finite() && s.velocity.is_finite() && s.spin.is_finite());
        prop_assert!(s.position.y>=TABLE_SURFACE-1e-6 && s.velocity.y>0.0);
    }
}
