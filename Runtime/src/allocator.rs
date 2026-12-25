//! The runtime allocator and its platform-specific memory pressure hook.

#[cfg(target_env = "musl")]
#[global_allocator]
static ALLOCATOR: mimalloc::MiMalloc = mimalloc::MiMalloc;

#[cfg(target_os = "macos")]
extern "C" {
    /// libSystem: returns free memory of `zone` (every zone for null) to the
    /// system, up to `goal` bytes (0: all it can).
    fn malloc_zone_pressure_relief(zone: *mut libc::c_void, goal: usize) -> usize;
}

/// Give the allocator's freed memory back to the system now.
pub fn release_memory() {
    #[cfg(target_os = "macos")]
    unsafe {
        malloc_zone_pressure_relief(std::ptr::null_mut(), 0);
    }
    #[cfg(all(target_os = "linux", target_env = "gnu"))]
    unsafe {
        libc::malloc_trim(0);
    }
    #[cfg(all(target_os = "linux", target_env = "musl"))]
    unsafe {
        libmimalloc_sys::mi_collect(true);
    }
}
