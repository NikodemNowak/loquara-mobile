//! C ABI for Swift and JNI. Documented in `include/loquara_core.h`.
//!
//! # Safety
//!
//! String arguments must be NUL-terminated or null, handles must come from [`loquara_open`] or
//! [`loquara_stream_start`] and not be used after [`loquara_close`] or [`loquara_stream_free`], and
//! buffers must have at least the given length.
#![allow(clippy::missing_safety_doc)]
#![allow(
    clippy::undocumented_unsafe_blocks,
    reason = "they all rely on the promises above"
)]

use std::ffi::{CStr, CString, c_char, c_void};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::Path;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::{ptr, slice};

use serde::Serialize;

use crate::recognizer::Recognizer;
use crate::store::{self, StoreError};
use crate::stream::Stream;

/// Bumped whenever the C ABI changes.
const API_VERSION: u32 = 4;

/// Results of `loquara_pack_download` and `loquara_pack_remove`.
const OK: i32 = 0;
const FAILED: i32 = 1;
const CANCELLED: i32 = 2;
const NETWORK: i32 = 3;
const STORAGE: i32 = 4;

pub struct Handle(Arc<Mutex<Recognizer>>);

impl Handle {
    fn lock(&self) -> MutexGuard<'_, Recognizer> {
        lock(&self.0)
    }
}

pub struct StreamHandle(Mutex<Stream>);

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    // A panic while recognizing leaves nothing half-written that a later call would trip over.
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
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

unsafe fn audio<'a>(samples: *const f32, count: usize) -> &'a [f32] {
    if samples.is_null() || count == 0 {
        return &[];
    }
    unsafe { slice::from_raw_parts(samples, count) }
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

/// JSON of what `f` returns, or NULL and the reason in `err`.
unsafe fn json<T: Serialize>(
    err: *mut c_char,
    err_len: usize,
    f: impl FnOnce() -> Result<T, String>,
) -> *mut c_char {
    let result = guard(|| serde_json::to_string(&f()?).map_err(|e| e.to_string()));
    match result {
        Ok(json) => into_c(json),
        Err(message) => {
            unsafe { write_error(&message, err, err_len) };
            ptr::null_mut()
        }
    }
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
                StoreError::Network(_) => NETWORK,
                StoreError::Storage(_) => STORAGE,
                StoreError::UnknownPack | StoreError::Corrupted => FAILED,
            };
            (code, e.to_string())
        }
        Err(message) => (FAILED, message),
    };
    unsafe { write_error(&message, err, err_len) };
    code
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_choose_kernel(
    folder: *const c_char,
    version: *const c_char,
) -> *mut c_char {
    let (Some(folder), Some(version)) = (unsafe { (text(folder), text(version)) }) else {
        return ptr::null_mut();
    };
    let report = guard(|| Ok(crate::kernel::choose(Path::new(folder), version).to_string()));
    into_c(report.unwrap_or_else(|reason| reason))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_open(root: *const c_char, threads: u32) -> *mut Handle {
    let Some(root) = (unsafe { text(root) }) else {
        return ptr::null_mut();
    };
    let recognizer = Recognizer::new(root.into(), threads as usize);
    Box::into_raw(Box::new(Handle(Arc::new(Mutex::new(recognizer)))))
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
    let (handle, samples) = unsafe { (handle.as_ref(), audio(samples, count)) };
    let (languages, vocabulary) = unsafe { (text(languages), text(vocabulary)) };
    unsafe {
        json(err, err_len, || {
            let handle = handle.ok_or("the recognizer is closed")?;
            handle.lock().transcribe(
                samples,
                &lines(languages.unwrap_or_default()),
                &lines(vocabulary.unwrap_or_default()),
            )
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_foreign_language(
    handle: *const Handle,
    samples: *const f32,
    count: usize,
    languages: *const c_char,
    err: *mut c_char,
    err_len: usize,
) -> *mut c_char {
    let (handle, samples) = unsafe { (handle.as_ref(), audio(samples, count)) };
    let languages = unsafe { text(languages) }.unwrap_or_default();
    let found = guard(|| {
        let handle = handle.ok_or("the recognizer is closed")?;
        handle.lock().foreign_language(samples, &lines(languages))
    });
    match found {
        Ok(language) => into_c(language.unwrap_or_default().to_owned()),
        Err(message) => {
            unsafe { write_error(&message, err, err_len) };
            ptr::null_mut()
        }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_stream_start(
    handle: *const Handle,
    languages: *const c_char,
    vocabulary: *const c_char,
    err: *mut c_char,
    err_len: usize,
) -> *mut StreamHandle {
    let handle = unsafe { handle.as_ref() };
    let (languages, vocabulary) = unsafe { (text(languages), text(vocabulary)) };
    let result = guard(|| {
        let handle = handle.ok_or("the recognizer is closed")?;
        Stream::start(
            handle.0.clone(),
            &lines(languages.unwrap_or_default()),
            &lines(vocabulary.unwrap_or_default()),
        )
    });
    match result {
        Ok(stream) => Box::into_raw(Box::new(StreamHandle(Mutex::new(stream)))),
        Err(message) => {
            unsafe { write_error(&message, err, err_len) };
            ptr::null_mut()
        }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_stream_push(
    stream: *const StreamHandle,
    samples: *const f32,
    count: usize,
    err: *mut c_char,
    err_len: usize,
) -> *mut c_char {
    let (stream, samples) = unsafe { (stream.as_ref(), audio(samples, count)) };
    unsafe {
        json(err, err_len, || {
            lock(&stream.ok_or("the stream is closed")?.0).push(samples)
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_stream_finish(
    stream: *const StreamHandle,
    err: *mut c_char,
    err_len: usize,
) -> *mut c_char {
    let stream = unsafe { stream.as_ref() };
    unsafe {
        json(err, err_len, || {
            lock(&stream.ok_or("the stream is closed")?.0).finish()
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_stream_free(stream: *mut StreamHandle) {
    if !stream.is_null() {
        drop(unsafe { Box::from_raw(stream) });
    }
}

#[cfg(test)]
mod tests {
    use proptest::prelude::*;

    use super::*;

    proptest! {
        #![proptest_config(ProptestConfig { cases: if cfg!(miri) { 8 } else { 256 }, failure_persistence: None, ..ProptestConfig::default() })]

        #[test]
        fn errors_fit_into_any_buffer(message in "\\PC{0,12}", size in 0_usize..40) {
            let mut buffer = vec![0x7f_u8; size + 1];
            unsafe { write_error(&message, buffer.as_mut_ptr().cast(), size) };
            prop_assert_eq!(buffer[size], 0x7f, "written behind the end");
            if size > 0 {
                let written = CStr::from_bytes_until_nul(&buffer).unwrap().to_str().unwrap();
                prop_assert!(message.starts_with(written));
                prop_assert!(written.len() + 4 >= message.len().min(size));
            }
        }
    }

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
            assert!(loquara_choose_kernel(null, null).is_null());
            assert!(!loquara_preload(ptr::null(), null, err, 64));
            assert_ne!(error[0], 0);
            assert_eq!(loquara_pack_remove(null, null, err, 64), FAILED);
            let text = loquara_transcribe(ptr::null(), ptr::null(), 0, null, null, err, 64);
            assert!(text.is_null());
            assert!(loquara_foreign_language(ptr::null(), ptr::null(), 0, null, err, 64).is_null());

            loquara_stream_free(ptr::null_mut());
            assert!(loquara_stream_start(ptr::null(), null, null, err, 64).is_null());
            assert!(loquara_stream_push(ptr::null(), ptr::null(), 0, err, 64).is_null());
            assert!(loquara_stream_finish(ptr::null(), err, 64).is_null());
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
    fn a_stream_reports_what_went_wrong_in_the_background() {
        let dir = tempfile::tempdir().unwrap();
        let root = CString::new(dir.path().to_str().unwrap()).unwrap();
        let mut error = [0_u8; 128];
        let err: *mut c_char = error.as_mut_ptr().cast();
        unsafe {
            let handle = loquara_open(root.as_ptr(), 1);
            assert!(loquara_stream_start(handle, c"".as_ptr(), ptr::null(), err, 128).is_null());

            let stream = loquara_stream_start(handle, c"pl".as_ptr(), ptr::null(), err, 128);
            // A stream may outlive the recognizer.
            loquara_close(handle);
            assert!(loquara_stream_finish(stream, err, 128).is_null());
            let message = CStr::from_ptr(err).to_str().unwrap().to_owned();
            assert!(message.contains("no language pack"), "{message}");
            // Later calls fail for the same reason.
            assert!(loquara_stream_push(stream, [0.0; 9].as_ptr(), 9, err, 128).is_null());
            assert_eq!(CStr::from_ptr(err).to_str(), Ok(message.as_str()));
            loquara_stream_free(stream);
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
