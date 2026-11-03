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
