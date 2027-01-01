//! A file mapped read-only (x86-64 Windows and Unix), for weights the kernels read where they are: the pages belong to
//! the system's file cache, which every process with the same file shares and which it can drop without writing.

use alloc::sync::Arc;
use std::fs::File;

pub struct Map {
    p: *const u8,
    len: usize,
}

// SAFETY: read-only memory, valid until the drop.
#[allow(unsafe_code)]
unsafe impl Send for Map {}
#[allow(unsafe_code)]
unsafe impl Sync for Map {}

impl Map {
    /// The whole of `file`, which nobody may change or cut short while it is mapped (Windows refuses to).
    ///
    /// # Safety
    /// That.
    #[allow(unsafe_code)]
    pub unsafe fn new(file: &File) -> Option<Map> {
        let len = usize::try_from(file.metadata().ok()?.len()).ok().filter(|&n| n > 0 && n <= isize::MAX as usize)?;
        // SAFETY: an open file and its length.
        let p = unsafe { sys::map(file, len) }?;
        Some(Map { p, len })
    }
}

impl core::ops::Deref for Map {
    type Target = [u8];
    #[allow(unsafe_code)]
    fn deref(&self) -> &[u8] {
        // SAFETY: `len` mapped bytes (`new`).
        unsafe { core::slice::from_raw_parts(self.p, self.len) }
    }
}

impl Drop for Map {
    #[allow(unsafe_code)]
    fn drop(&mut self) {
        // SAFETY: mapped in `new`, unmapped once.
        unsafe { sys::unmap(self.p, self.len) }
    }
}

/// Some bytes of a mapped file, which stays mapped as long as they are held.
pub struct Part {
    map: Arc<Map>,
    at: usize,
    len: usize,
}

impl Part {
    /// `bytes`, if they are inside the map.
    pub fn of(map: &Arc<Map>, bytes: &[u8]) -> Option<Part> {
        let at = (bytes.as_ptr() as usize).checked_sub(map.p as usize)?;
        (at.checked_add(bytes.len())? <= map.len).then(|| Part { map: map.clone(), at, len: bytes.len() })
    }

    pub fn bytes(&self) -> &[u8] {
        &self.map[self.at..self.at + self.len]
    }
}

#[cfg(windows)]
#[allow(unsafe_code)]
mod sys {
    use core::ffi::c_void;
    use std::os::windows::io::AsRawHandle;

    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn CreateFileMappingW(file: *mut c_void, attributes: *const c_void, protect: u32, high: u32, low: u32, name: *const u16) -> *mut c_void;
        fn MapViewOfFile(mapping: *mut c_void, access: u32, high: u32, low: u32, bytes: usize) -> *mut c_void;
        fn UnmapViewOfFile(at: *const c_void) -> i32;
        fn CloseHandle(h: *mut c_void) -> i32;
    }

    pub unsafe fn map(file: &std::fs::File, _: usize) -> Option<*const u8> {
        const PAGE_READONLY: u32 = 2;
        const FILE_MAP_READ: u32 = 4;
        // SAFETY: an open file; the view keeps the mapping alive after its handle is closed.
        unsafe {
            let m = CreateFileMappingW(file.as_raw_handle() as _, core::ptr::null(), PAGE_READONLY, 0, 0, core::ptr::null());
            if m.is_null() {
                return None;
            }
            let p = MapViewOfFile(m, FILE_MAP_READ, 0, 0, 0);
            CloseHandle(m);
            (!p.is_null()).then_some(p as *const u8)
        }
    }

    pub unsafe fn unmap(p: *const u8, _: usize) {
        // SAFETY: the caller's: a view from `map`.
        unsafe { UnmapViewOfFile(p as _) };
    }
}

#[cfg(unix)]
#[allow(unsafe_code)]
mod sys {
    use core::ffi::{c_int, c_void};
    use std::os::fd::AsRawFd;

    unsafe extern "C" {
        fn mmap(at: *mut c_void, len: usize, prot: c_int, flags: c_int, fd: c_int, offset: i64) -> *mut c_void;
        fn munmap(at: *mut c_void, len: usize) -> c_int;
    }

    pub unsafe fn map(file: &std::fs::File, len: usize) -> Option<*const u8> {
        const PROT_READ: c_int = 1;
        const MAP_PRIVATE: c_int = 2;
        // SAFETY: an open file of len bytes; anywhere in memory.
        let p = unsafe { mmap(core::ptr::null_mut(), len, PROT_READ, MAP_PRIVATE, file.as_raw_fd(), 0) };
        (p as isize != -1).then_some(p as *const u8)
    }

    pub unsafe fn unmap(p: *const u8, len: usize) {
        // SAFETY: the caller's: from `map`.
        unsafe { munmap(p as _, len) };
    }
}
