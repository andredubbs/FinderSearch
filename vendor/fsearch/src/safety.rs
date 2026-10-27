//! Workstation-safe bounds shared by daemon, CLI and embedded engine.
use std::path::{Path, PathBuf};

pub const MAX_WORKERS: usize = 2;
pub const ALLOW_WARM_SPIN: bool = false;
const HOLD: &str = ".local/state/automation-run/paused/fsearch";

pub fn pause_marker(home: &str) -> PathBuf { Path::new(home).join(HOLD) }

/// The native helper must not start an unsupervised copy of itself.
pub fn daemon_launcher(home: &str) -> PathBuf {
    Path::new(home).join(".local/bin/fsearch")
}

fn admission_error(held: bool, pressure: Option<u32>) -> Option<&'static str> {
    if held {
        Some("FSearch is paused during workstation recovery; do not remove the hold or retry automatically")
    } else if pressure != Some(1) {
        Some("FSearch deferred: macOS memory pressure is not normal or could not be measured")
    } else { None }
}

/// Must run before any index mapping, watcher, socket connection or daemon spawn.
pub fn check_start(home: &str) -> Result<(), String> {
    let held = pause_marker(home).try_exists().map_err(|error| format!("cannot check FSearch recovery hold: {error}"))?;
    // Checking a recovery hold does not need to invoke even a pressure probe.
    if let Some(reason) = admission_error(held, if held { None } else { memory_pressure() }) {
        return Err(reason.into());
    }
    Ok(())
}

#[cfg(target_os = "macos")]
fn memory_pressure() -> Option<u32> {
    use std::ffi::{c_char, c_int, c_void};
    unsafe extern "C" {
        fn sysctlbyname(name: *const c_char, oldp: *mut c_void, oldlenp: *mut usize,
                        newp: *mut c_void, newlen: usize) -> c_int;
    }
    let mut value = 0u32;
    let mut size = std::mem::size_of::<u32>();
    let code = unsafe { sysctlbyname(c"kern.memorystatus_vm_pressure_level".as_ptr(),
        (&raw mut value).cast(), &mut size, std::ptr::null_mut(), 0) };
    (code == 0 && size == std::mem::size_of::<u32>()).then_some(value)
}

#[cfg(not(target_os = "macos"))]
fn memory_pressure() -> Option<u32> { None }

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn existing_hold_path_is_shared_across_routes() {
        assert_eq!(pause_marker("/fixture"), Path::new("/fixture/.local/state/automation-run/paused/fsearch"));
    }
    #[test]
    fn daemon_autostart_uses_the_supervised_canonical_shim() {
        assert_eq!(daemon_launcher("/fixture"), Path::new("/fixture/.local/bin/fsearch"));
    }
    #[test]
    fn recovery_hold_wins_even_with_normal_memory() {
        assert!(admission_error(true, Some(1)).unwrap().contains("paused"));
    }
    #[test]
    fn warning_critical_unknown_or_bad_probes_fail_closed() {
        for level in [None, Some(0), Some(2), Some(4), Some(99)] {
            assert!(admission_error(false, level).is_some(), "{level:?}");
        }
    }
    #[test]
    fn normal_memory_without_hold_is_admitted() { assert!(admission_error(false, Some(1)).is_none()); }
    #[test]
    fn work_is_bounded_and_never_busy_spins_between_requests() {
        assert_eq!(MAX_WORKERS, 2);
        assert!(!ALLOW_WARM_SPIN);
    }
}
