//! Save a baseline with `cargo bench -p pingpong_core -- --save-baseline main`;
//! compare a change with `cargo bench -p pingpong_core -- --baseline main`.
use criterion::{criterion_group, criterion_main, BatchSize, Criterion};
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
    c.bench_function("soft_net_active_tick", |b| {
        b.iter_batched(
            SoftNet::default,
            |mut net| black_box(net.step(black_box(1.0 / 180.0))),
            BatchSize::SmallInput,
        )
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
criterion_group!(benches, physics);
criterion_main!(benches);
