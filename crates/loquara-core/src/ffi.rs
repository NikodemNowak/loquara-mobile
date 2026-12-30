//! C ABI for Swift and JNI. Documented in `include/loquara_core.h`.
//!
//! # Safety
//!
//! String arguments must be NUL-terminated or null, handles must come from [`loquara_open`] and not
//! be used after [`loquara_close`], and buffers must have at least the given length.
#![allow(clippy::missing_safety_doc)]

use std::ffi::{CStr, CString, c_char, c_void};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::Path;
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::{ptr, slice};

use crate::recognizer::Recognizer;
use crate::store::{self, StoreError};

/// Bumped whenever the C ABI changes.
const API_VERSION: u32 = 2;

/// Results of `loquara_pack_download` and `loquara_pack_remove`.
const OK: i32 = 0;
const FAILED: i32 = 1;
const CANCELLED: i32 = 2;
const NETWORK: i32 = 3;
const STORAGE: i32 = 4;

pub struct Handle(Mutex<Recognizer>);

impl Handle {
    fn lock(&self) -> MutexGuard<'_, Recognizer> {
        // A panic while recognizing leaves nothing half-written that a later call would trip over.
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

/// Return `false` to cancel the download.
pub type ProgressCallback =
    Option<unsafe extern "C" fn(user: *mut c_void, done: u64, total: u64) -> bool>;

/// A panic must not cross the C ABI: it would abort the whole app.
fn guard<T>(f: impl FnOnce() -> Result<T, String>) -> Result<T, String> {
    catch_unwind(AssertUnwindSafe(f)).unwrap_or_else(|payload| {
        let reason = payload
            .downcast_ref::<&str>()
            .map(|s| (*s).to_owned())
            .or_else(|| payload.downcast_ref::<String>().cloned())
            .unwrap_or_else(|| "unknown".to_owned());
        Err(format!("internal error: {reason}"))
    })
}

unsafe fn text<'a>(p: *const c_char) -> Option<&'a str> {
    if p.is_null() {
        return None;
    }
    unsafe { CStr::from_ptr(p) }.to_str().ok()
}

/// Items of a newline-separated list, without blanks.
fn lines(list: &str) -> Vec<&str> {
    list.lines()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .collect()
}

fn into_c(s: String) -> *mut c_char {
    CString::new(s.replace('\0', "")).map_or(ptr::null_mut(), CString::into_raw)
}

unsafe fn write_error(message: &str, err: *mut c_char, err_len: usize) {
    if err.is_null() || err_len == 0 {
        return;
    }
    // Cut on a character boundary: callers decode this as UTF-8.
    let mut len = message.len().min(err_len - 1);
    while !message.is_char_boundary(len) {
        len -= 1;
    }
    unsafe {
        ptr::copy_nonoverlapping(message.as_ptr().cast(), err, len);
        *err.add(len) = 0;
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn loquara_api_version() -> u32 {
    API_VERSION
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_string_free(s: *mut c_char) {
    if !s.is_null() {
        drop(unsafe { CString::from_raw(s) });
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn loquara_catalogue_json() -> *mut c_char {
    into_c(crate::catalogue::to_json())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_installed_packs(root: *const c_char) -> *mut c_char {
    let Some(root) = (unsafe { text(root) }) else {
        return ptr::null_mut();
    };
    let keys: Vec<_> = store::installed(Path::new(root))
        .iter()
        .map(|pack| pack.key)
        .collect();
    into_c(keys.join("\n"))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_pack_download(
    root: *const c_char,
    pack: *const c_char,
    on_progress: ProgressCallback,
    user: *mut c_void,
    err: *mut c_char,
    err_len: usize,
) -> i32 {
    let (root, pack) = unsafe { (text(root), text(pack)) };
    let report = |done, total| on_progress.is_none_or(|f| unsafe { f(user, done, total) });
    unsafe {
        store_call(root, pack, err, err_len, |r, p| {
            store::download(r, p, report)
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_pack_remove(
    root: *const c_char,
    pack: *const c_char,
    err: *mut c_char,
    err_len: usize,
) -> i32 {
    let (root, pack) = unsafe { (text(root), text(pack)) };
    unsafe { store_call(root, pack, err, err_len, store::remove) }
}

unsafe fn store_call(
    root: Option<&str>,
    pack: Option<&str>,
    err: *mut c_char,
    err_len: usize,
    call: impl FnOnce(&Path, &str) -> Result<(), StoreError>,
) -> i32 {
    let result = guard(|| {
        let root = root.ok_or("root is not valid text")?;
        let pack = pack.ok_or("pack is not valid text")?;
        Ok(call(Path::new(root), pack))
    });
    let (code, message) = match result {
        Ok(Ok(())) => return OK,
        Ok(Err(e)) => {
            let code = match e {
                StoreError::Cancelled => CANCELLED,
                StoreError::Network(_) | StoreError::Corrupted => NETWORK,
                StoreError::Storage(_) => STORAGE,
                StoreError::UnknownPack => FAILED,
            };
            (code, e.to_string())
        }
        Err(message) => (FAILED, message),
    };
    unsafe { write_error(&message, err, err_len) };
    code
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_open(root: *const c_char, threads: u32) -> *mut Handle {
    let Some(root) = (unsafe { text(root) }) else {
        return ptr::null_mut();
    };
    let recognizer = Recognizer::new(root.into(), threads as usize);
    Box::into_raw(Box::new(Handle(Mutex::new(recognizer))))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_save_memory(handle: *const Handle) {
    if let Some(handle) = unsafe { handle.as_ref() } {
        handle.lock().save_memory();
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_close(handle: *mut Handle) {
    if !handle.is_null() {
        drop(unsafe { Box::from_raw(handle) });
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_preload(
    handle: *const Handle,
    languages: *const c_char,
    err: *mut c_char,
    err_len: usize,
) -> bool {
    let (handle, languages) = unsafe { (handle.as_ref(), text(languages)) };
    let result = guard(|| {
        let handle = handle.ok_or("the recognizer is closed")?;
        handle.lock().preload(&lines(languages.unwrap_or_default()))
    });
    if let Err(message) = &result {
        unsafe { write_error(message, err, err_len) };
    }
    result.is_ok()
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_unload(handle: *const Handle) {
    if let Some(handle) = unsafe { handle.as_ref() } {
        handle.lock().unload();
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_transcribe(
    handle: *const Handle,
    samples: *const f32,
    count: usize,
    languages: *const c_char,
    vocabulary: *const c_char,
    err: *mut c_char,
    err_len: usize,
) -> *mut c_char {
    let handle = unsafe { handle.as_ref() };
    let samples = if samples.is_null() || count == 0 {
        &[]
    } else {
        unsafe { slice::from_raw_parts(samples, count) }
    };
    let (languages, vocabulary) = unsafe { (text(languages), text(vocabulary)) };
    let result = guard(|| {
        let handle = handle.ok_or("the recognizer is closed")?;
        let transcript = handle.lock().transcribe(
            samples,
            &lines(languages.unwrap_or_default()),
            &lines(vocabulary.unwrap_or_default()),
        )?;
        serde_json::to_string(&transcript).map_err(|e| e.to_string())
    });
    match result {
        Ok(json) => into_c(json),
        Err(message) => {
            unsafe { write_error(&message, err, err_len) };
            ptr::null_mut()
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    unsafe fn take(s: *mut c_char) -> String {
        let copy = unsafe { CStr::from_ptr(s) }.to_str().unwrap().to_owned();
        unsafe { loquara_string_free(s) };
        copy
    }

    #[test]
    fn panics_become_errors() {
        let result = guard::<()>(|| panic!("boom"));
        assert_eq!(result.unwrap_err(), "internal error: boom");
    }

    #[test]
    fn errors_are_cut_on_a_character_boundary() {
        let mut buffer = [0x7f_u8; 4];
        unsafe { write_error("aąż", buffer.as_mut_ptr().cast(), buffer.len()) };
        let message = CStr::from_bytes_until_nul(&buffer).unwrap();
        assert_eq!(message.to_str().unwrap(), "aą");
    }

    #[test]
    fn lists_ignore_blank_items() {
        assert_eq!(lines("pl\n\n en \n"), ["pl", "en"]);
        assert!(lines(" \n").is_empty());
    }

    #[test]
    fn tolerates_null_arguments() {
        let null = ptr::null();
        let mut error = [0_u8; 64];
        let err: *mut c_char = error.as_mut_ptr().cast();
        unsafe {
            loquara_string_free(ptr::null_mut());
            loquara_close(ptr::null_mut());
            loquara_unload(ptr::null());
            loquara_save_memory(ptr::null());
            assert!(loquara_open(null, 0).is_null());
            assert!(loquara_installed_packs(null).is_null());
            assert!(!loquara_preload(ptr::null(), null, err, 64));
            assert_ne!(error[0], 0);
            assert_eq!(loquara_pack_remove(null, null, err, 64), FAILED);
            let text = loquara_transcribe(ptr::null(), ptr::null(), 0, null, null, err, 64);
            assert!(text.is_null());
        }
    }

    #[test]
    fn works_end_to_end_without_a_model() {
        let dir = tempfile::tempdir().unwrap();
        let root = CString::new(dir.path().to_str().unwrap()).unwrap();
        let mut error = [0_u8; 128];
        unsafe {
            assert_eq!(take(loquara_installed_packs(root.as_ptr())), "");
            assert!(take(loquara_catalogue_json()).contains("pl-cs-sk"));

            let handle = loquara_open(root.as_ptr(), 1);
            let empty = loquara_transcribe(
                handle,
                ptr::null(),
                0,
                c"pl".as_ptr(),
                ptr::null(),
                ptr::null_mut(),
                0,
            );
            assert_eq!(take(empty), r#"{"text":"","language":""}"#);
            assert!(!loquara_preload(
                handle,
                c"pl".as_ptr(),
                error.as_mut_ptr().cast(),
                error.len()
            ));
            let message = CStr::from_bytes_until_nul(&error).unwrap();
            assert!(message.to_str().unwrap().contains("no language pack"));
            loquara_close(handle);
        }
    }

    #[test]
    fn a_download_can_be_cancelled_before_it_starts() {
        unsafe extern "C" fn stop(_: *mut c_void, _: u64, _: u64) -> bool {
            false
        }
        let dir = tempfile::tempdir().unwrap();
        let root = CString::new(dir.path().to_str().unwrap()).unwrap();
        let code = unsafe {
            loquara_pack_download(
                root.as_ptr(),
                c"pl-cs-sk".as_ptr(),
                Some(stop),
                ptr::null_mut(),
                ptr::null_mut(),
                0,
            )
        };
        assert_eq!(code, CANCELLED);
    }
}
