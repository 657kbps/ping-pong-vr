//! Save a baseline with `cargo bench -p pingpong_core -- --save-baseline main`;
//! compare a change with `cargo bench -p pingpong_core -- --baseline main`.
use criterion::{criterion_group, criterion_main, BatchSize, BenchmarkId, Criterion};
use pingpong_core::{net::SoftNet, trajectory, *};
use std::hint::black_box;

fn physics(c: &mut Criterion) {
    let profile = PhysicsProfile::default();
    let rubber = RubberProfile::default();
    let position = DVec3::new(1.25, 1.1, 0.0);
    let velocity = DVec3::new(5.0, -1.0, 0.3);
    let spin = DVec3::new(30.0, 10.0, 100.0);
    c.bench_function("air_acceleration", |b| {
        b.iter(|| air_acceleration(black_box(velocity), black_box(spin), black_box(&profile)))
    });
    c.bench_function("flight_180hz_tick", |b| {
        b.iter(|| {
            integrate_flight(
                black_box(position),
                black_box(velocity),
                black_box(spin),
                black_box(1.0 / 180.0),
                black_box(&profile),
            )
        })
    });
    c.bench_function("table_bounce", |b| {
        b.iter(|| table_bounce(black_box(velocity), black_box(spin), black_box(&profile)))
    });
    c.bench_function("rubber_contact", |b| {
        b.iter(|| {
            rubber_contact(
                -DVec3::X,
                black_box(velocity),
                black_box(spin),
                -DVec3::X,
                black_box(&rubber),
                black_box(&profile),
            )
        })
    });
    c.bench_function("return_window", |b| {
        b.iter(|| {
            trajectory::return_window(
                black_box(DVec3::new(-1.0, 1.1, 0.0)),
                black_box(DVec3::new(6.0, 1.0, 0.0)),
                black_box(spin),
                0,
                1.6,
                black_box(&profile),
            )
        })
    });
    c.bench_function("solve_stroke_batch", |b| {
        b.iter(|| {
            trajectory::solve_stroke(
                black_box(position),
                black_box(velocity),
                black_box(spin),
                black_box(&rubber),
                black_box(&profile),
            )
        })
    });
    c.bench_function("ai_intercept_stream", |b| {
        b.iter(|| pingpong_core::ai::intercept(
            black_box(DVec3::new(-1.5, 1.0, 0.2)), DVec3::new(6.0, 1.5, 0.0), DVec3::ZERO,
            0, DVec3::new(1.65, 1.13, 0.12), 40.0, f64::INFINITY, 1.95, black_box(&profile)))
    });
    c.bench_function("ai_leave_out_ball", |b| {
        b.iter(|| pingpong_core::ai::should_leave(
            black_box(DVec3::new(-1.5, 1.15, -0.84)), DVec3::new(4.0, 2.4, -0.1), DVec3::ZERO,
            0, black_box(&profile)))
    });
    c.bench_function("ai_block_stroke", |b| {
        b.iter(|| pingpong_core::ai::solve(black_box(position), black_box(velocity), black_box(spin),
            DVec3::new(-1.0, 0.76, -0.5), 16.0, pingpong_core::ai::Technique::Block, 6,
            black_box(&rubber), black_box(&profile)))
    });
    c.bench_function("ai_tactical_stroke", |b| {
        b.iter(|| pingpong_core::ai::solve(black_box(position), black_box(velocity), black_box(spin),
            DVec3::new(-1.0, 0.76, -0.5), 16.0, pingpong_core::ai::Technique::Topspin, 6,
            black_box(&rubber), black_box(&profile)))
    });
    c.bench_function("ai_feed_stroke", |b| {
        b.iter(|| pingpong_core::ai::solve(black_box(position), DVec3::new(5.0, -1.0, 0.0), DVec3::ZERO,
            DVec3::new(-0.82, 0.76, 0.0), 2.6, pingpong_core::ai::Technique::Feed, 1,
            black_box(&rubber), black_box(&profile)))
    });
    c.bench_function("ai_lob_stroke", |b| {
        b.iter(|| pingpong_core::ai::solve(black_box(position), black_box(velocity), black_box(spin),
            DVec3::new(-1.0, 0.76, -0.5), 16.0, pingpong_core::ai::Technique::Lob, 6,
            black_box(&rubber), black_box(&profile)))
    });
    c.bench_function("ai_serve_four_candidates", |b| {
        b.iter_batched(|| pingpong_core::ai::ServeSearch::new(DVec3::new(1.52, 1.08, 0.1),
            DVec3::new(0.0, 120.0, -120.0), DVec3::new(-0.35, 0.76, -0.4)),
            |mut search| black_box(search.advance(4, black_box(&profile))), BatchSize::SmallInput)
    });
    c.bench_function("soft_net_active_tick", |b| {
        b.iter_batched(
            SoftNet::default,
            |mut net| black_box(net.step(black_box(1.0 / 180.0))),
            BatchSize::SmallInput,
        )
    });
    c.bench_function("soft_net_tape_contact", |b| {
        b.iter_batched(SoftNet::default, |mut net| black_box(net.resolve_ball(
            DVec3::new(0.0, NET_TOP + 0.03, 0.13), DVec3::new(0.0, NET_TOP + 0.01, 0.13),
            DVec3::new(0.0, -1.0, 0.0), DVec3::Z * 100.0, BALL_MASS)), BatchSize::SmallInput)
    });
    let mut contact_fixture = SoftNet::default();
    assert!(
        contact_fixture
            .resolve_ball(
                DVec3::new(-0.05, 0.84, 0.0),
                DVec3::new(0.05, 0.84, 0.0),
                DVec3::X * 12.0,
                spin,
                BALL_MASS
            )
            .touched,
        "the contact benchmark must exercise cloth response, not broadphase rejection"
    );
    c.bench_function("soft_net_swept_ball", |b| {
        b.iter_batched(
            SoftNet::default,
            |mut net| {
                black_box(net.resolve_ball(
                    DVec3::new(-0.05, 0.84, 0.0),
                    DVec3::new(0.05, 0.84, 0.0),
                    DVec3::X * 12.0,
                    spin,
                    BALL_MASS,
                ))
            },
            BatchSize::SmallInput,
        )
    });
}
// Parse profiles outside timed loops. Keeping both versions in one benchmark
// process makes their table lookup and trajectory-search costs comparable.
fn measured_physics(c: &mut Criterion) {
    let profiles = [
        PhysicsProfile::from_json(include_str!("../../../physics_profiles/measured-v4.json"))
            .expect("measured-v4 benchmark profile"),
        PhysicsProfile::from_json(include_str!("../../../physics_profiles/measured-v5.json"))
            .expect("measured-v5 benchmark profile"),
    ];
    let mut group = c.benchmark_group("measured");
    let position = DVec3::new(1.25, 1.1, 0.0);
    let spin = DVec3::new(30.0, 10.0, 100.0);
    for profile in &profiles {
        for (case, velocity) in [
            ("low", DVec3::new(5.0, -1.0, 0.3)),
            ("high", DVec3::new(15.0, -1.0, 0.3)),
        ] {
            group.bench_with_input(
                BenchmarkId::new(format!("air_acceleration_{case}"), &profile.profile_id),
                profile,
                |b, p| {
                    b.iter(|| air_acceleration(black_box(velocity), black_box(spin), black_box(p)))
                },
            );
            group.bench_with_input(
                BenchmarkId::new(format!("flight_180hz_tick_{case}"), &profile.profile_id),
                profile,
                |b, p| {
                    b.iter(|| {
                        integrate_flight(
                            black_box(position),
                            black_box(velocity),
                            black_box(spin),
                            black_box(1.0 / 180.0),
                            black_box(p),
                        )
                    })
                },
            );
        }
        group.bench_with_input(
            BenchmarkId::new("return_window", &profile.profile_id),
            profile,
            |b, p| {
                b.iter(|| {
                    trajectory::return_window(
                        black_box(DVec3::new(-1.0, 1.1, 0.0)),
                        black_box(DVec3::new(6.0, 1.0, 0.0)),
                        black_box(spin),
                        0,
                        1.6,
                        black_box(p),
                    )
                })
            },
        );
        let rubber = profile.rubber_presets.get("balanced").unwrap();
        group.bench_with_input(
            BenchmarkId::new("solve_stroke_batch", &profile.profile_id),
            profile,
            |b, p| {
                b.iter(|| {
                    trajectory::solve_stroke(
                        black_box(position),
                        black_box(DVec3::new(5.0, -1.0, 0.3)),
                        black_box(spin),
                        black_box(rubber),
                        black_box(p),
                    )
                })
            },
        );
    }
    group.finish();
}

criterion_group!(benches, physics, measured_physics);
criterion_main!(benches);
