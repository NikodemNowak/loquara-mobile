//! What the system knows about cores: how many fast ones there are, and (Apple) the quality-of-service class that decides
//! which kind of core a thread gets.

/// The number of fast cores: the Apple performance cores, or on Linux and Android the cores with at least half the
/// capacity of the fastest one (a phone's prime and big cores, not its little ones). None where the system does not
/// say. More threads than this ([`crate::Models::set_threads`]) put work on slow cores, which the fast ones then wait for.
pub fn fast_cores() -> Option<usize> {
    imp::fast_cores()
}

#[cfg(target_vendor = "apple")]
#[allow(unsafe_code)]
mod imp {
    unsafe extern "C" {
        fn sysctlbyname(name: *const core::ffi::c_char, old: *mut core::ffi::c_void, oldlen: *mut usize, new: *const core::ffi::c_void, newlen: usize) -> i32;
        fn qos_class_self() -> u32;
        fn pthread_set_qos_class_self_np(class: u32, relative_priority: i32) -> i32;
    }

    pub fn fast_cores() -> Option<usize> {
        let mut v = 0i32;
        let mut n = size_of::<i32>();
        // SAFETY: v holds n bytes; sysctlbyname writes at most n.
        let r = unsafe { sysctlbyname(c"hw.perflevel0.logicalcpu".as_ptr(), (&raw mut v).cast(), &mut n, core::ptr::null(), 0) };
        (r == 0 && v > 0).then_some(v as usize)
    }

    /// This thread's quality-of-service class (0: none).
    pub fn qos() -> u32 {
        // SAFETY: no arguments; reads the calling thread's own state.
        unsafe { qos_class_self() }
    }

    /// Gives this thread the class `qos` said of another one.
    pub fn set_qos(class: u32) {
        if class != 0 {
            // SAFETY: changes the calling thread alone; a class it does not take is an error code, and changes nothing.
            unsafe { pthread_set_qos_class_self_np(class, 0) };
        }
    }
}

#[cfg(any(target_os = "linux", target_os = "android"))]
mod imp {
    pub fn fast_cores() -> Option<usize> {
        let all = |file: &str| -> Vec<u64> {
            (0..256)
                .map_while(|c| std::path::Path::new(&format!("/sys/devices/system/cpu/cpu{c}")).exists().then_some(c))
                .filter_map(|c| std::fs::read_to_string(format!("/sys/devices/system/cpu/cpu{c}/{file}")).ok()?.trim().parse().ok())
                .collect()
        };
        super::fast(&all("cpu_capacity")).or_else(|| super::fast(&all("cpufreq/cpuinfo_max_freq")))
    }
}

#[cfg(not(any(target_vendor = "apple", target_os = "linux", target_os = "android")))]
mod imp {
    pub fn fast_cores() -> Option<usize> {
        None
    }
}

#[cfg(not(target_vendor = "apple"))]
mod no_qos {
    pub fn qos() -> u32 {
        0
    }
    pub fn set_qos(_: u32) {}
}

#[cfg(target_vendor = "apple")]
pub(crate) use imp::{qos, set_qos};
#[cfg(not(target_vendor = "apple"))]
pub(crate) use no_qos::{qos, set_qos};

/// How many of `speeds` are at least half the highest.
#[cfg_attr(not(any(target_os = "linux", target_os = "android", test)), allow(dead_code))]
fn fast(speeds: &[u64]) -> Option<usize> {
    let max = *speeds.iter().max()?;
    (max > 0).then(|| speeds.iter().filter(|&&s| 2 * s >= max).count())
}

#[cfg(test)]
mod tests {
    #[test]
    fn fast_cores() {
        use super::fast;
        assert_eq!(fast(&[]), None);
        assert_eq!(fast(&[1024; 4]), Some(4));
        assert_eq!(fast(&[250, 250, 250, 250, 780, 780, 780, 1024]), Some(4));
        // whatever this machine says, asking never fails
        assert!(super::fast_cores().is_none_or(|n| n > 0));
        super::set_qos(super::qos());
    }
}
