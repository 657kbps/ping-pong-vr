use glam::DVec3;
use pingpong_core::net::{SoftNet, BALL_MASS, PARTICLE_COUNT};
use std::alloc::{GlobalAlloc, Layout, System};
use std::cell::Cell;

struct CountingAllocator;
thread_local! {
    static TRACKING: Cell<bool> = const { Cell::new(false) };
    static ALLOCATIONS: Cell<usize> = const { Cell::new(0) };
}
fn record() {
    let _ = TRACKING.try_with(|tracking| {
        if tracking.get() {
            let _ = ALLOCATIONS.try_with(|count| count.set(count.get() + 1));
        }
    });
}
unsafe impl GlobalAlloc for CountingAllocator {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        record();
        unsafe { System.alloc(layout) }
    }
    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        record();
        unsafe { System.alloc_zeroed(layout) }
    }
    unsafe fn realloc(&self, ptr: *mut u8, layout: Layout, size: usize) -> *mut u8 {
        record();
        unsafe { System.realloc(ptr, layout, size) }
    }
    unsafe fn dealloc(&self, ptr: *mut u8, layout: Layout) {
        unsafe { System.dealloc(ptr, layout) }
    }
}
#[global_allocator]
static ALLOCATOR: CountingAllocator = CountingAllocator;

#[test]
fn net_step_contacts_and_texture_reuse_memory() {
    let mut net = SoftNet::default();
    let mut pixels = [0u8; PARTICLE_COUNT * 4];
    ALLOCATIONS.with(|count| count.set(0));
    TRACKING.with(|tracking| tracking.set(true));
    for _ in 0..180 {
        net.step(1.0 / 180.0);
        net.resolve_ball(
            DVec3::new(-0.03, 0.84, 0.1),
            DVec3::new(-0.01, 0.84, 0.1),
            DVec3::X * 7.0,
            DVec3::Z * 10.0,
            BALL_MASS,
        );
        net.paddle_contact(DVec3::new(-0.055, 0.845, 0.18), DVec3::X * 2.5);
        net.write_displacement_rgba(&mut pixels);
    }
    TRACKING.with(|tracking| tracking.set(false));
    assert_eq!(ALLOCATIONS.with(Cell::get), 0);
}

#[test]
fn ai_interception_and_stroke_search_allocate_nothing() {
    use pingpong_core::{ai, PhysicsProfile, RubberProfile};
    let profile = PhysicsProfile::default();
    let rubber = RubberProfile::default();
    let measured = PhysicsProfile::from_json(include_str!("../../../physics_profiles/measured-v5.json")).unwrap();
    ALLOCATIONS.with(|count| count.set(0));
    TRACKING.with(|tracking| tracking.set(true));
    let window = ai::intercept(
        DVec3::new(-1.5, 1.0, 0.2), DVec3::new(6.0, 1.5, 0.0), DVec3::ZERO,
        0, DVec3::new(1.65, 1.13, 0.12), 40.0, f64::INFINITY, 1.95, &profile,
    );
    let mut serve = ai::ServeSearch::new(DVec3::new(1.52, 1.08, 0.1),
        DVec3::new(0.0, 120.0, -120.0), DVec3::new(-0.35, 0.76, -0.4));
    while !serve.ready { serve.advance(4, &profile); }
    let shot = ai::solve(
        DVec3::new(1.25, 1.1, 0.1), DVec3::new(5.0, -1.0, 0.0), DVec3::ZERO,
        DVec3::new(-0.9, 0.76, -0.4), 16.0, ai::Technique::Banana, 6, &rubber, &profile,
    );
    let feed = ai::solve(DVec3::new(1.25, 1.1, 0.0), DVec3::new(5.0, -1.0, 0.0), DVec3::ZERO,
        DVec3::new(-0.82, 0.76, 0.0), 2.6, ai::Technique::Feed, 1, &rubber, &profile);
    let styled = ai::solve_styled(DVec3::new(1.25, 1.1, 0.0), DVec3::new(5.0, -1.0, 0.0), DVec3::ZERO,
        DVec3::new(-0.9, 0.76, -0.4), 12.0, ai::Technique::Topspin, 5,
        ai::ShotStyle { clearance: 0.15, pace: 0.85, spin: 1.2 }, &rubber, &profile);
    let mut recovered = [false; 2];
    for (index, (speed, preset)) in [(2.6, "soft"), (3.8, "balanced")].into_iter().enumerate() {
        let contact = ai::intercept(DVec3::new(-1.667271, 0.933859, 0.305586),
            DVec3::new(3.005557, 2.328522, 0.201496),
            DVec3::new(-20.425014, 9.501528, -144.409470), 0,
            DVec3::new(1.65, 1.13, 0.12), speed, f64::INFINITY, 1.95, &measured).unwrap();
        let stroke = ai::solve(contact.position, contact.velocity, contact.spin,
            DVec3::new(-0.82, 0.76, 0.0), speed, ai::Technique::Feed, index as i32 + 1,
            &measured.rubber_presets[preset], &measured);
        recovered[index] = stroke.valid && stroke.velocity.length() <= speed + 1e-9;
    }
    let leave = ai::should_leave(DVec3::new(-1.5, 1.15, -0.84),
        DVec3::new(4.0, 2.4, -0.1), DVec3::ZERO, 0, &measured);
    let bounced = ai::should_leave(DVec3::new(1.5, 1.0, 0.2),
        DVec3::new(3.0, 1.0, 0.0), DVec3::ZERO, 1, &measured);
    TRACKING.with(|tracking| tracking.set(false));
    assert!(leave && !bounced);
    assert!(recovered.into_iter().all(|valid| valid));
    assert!(window.is_some() && shot.valid && feed.valid && serve.valid && styled.valid && styled.local_evaluations <= 16);
    assert_eq!(ALLOCATIONS.with(Cell::get), 0);
}
