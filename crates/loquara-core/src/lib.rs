//! Shared offline speech-to-text core for Loquara Mobile (iOS & Android).
//!
//! Wraps Telegram's TinyASR (INT4 Zipformer + built-in Silero VAD) with:
//! - Automatic bounded peak gain normalization (`normalize_for_asr`, max +24 dB)
//!   so quiet phone/headset microphones never get dropped by VAD.
//! - Native BPE context biasing from the user's vocabulary (zero latency cost).
//! - Gzipped model download from Hugging Face with SHA-256 verification.
//! - Minimal C-ABI (`include/loquara_core.h`) for direct Swift (XCFramework)
//!   and Android (JNI) integration.

#![deny(unsafe_op_in_unsafe_fn)]

use std::collections::HashSet;
use std::ffi::{CStr, CString, c_char, c_void};
use std::fs;
use std::io::{Read, Write};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::Path;
use std::ptr;
use std::slice;
use std::time::Duration;

use flate2::read::GzDecoder;
use serde::Serialize;
use sha2::{Digest, Sha256};

pub const WEIGHTS_FILE: &str = "model.tzf";
pub const VAD_FILE: &str = "silero_vad.onnx";
/// Written after a full SHA-256 check so app launches do not re-hash ~40 MiB.
const VERIFIED_FILE: &str = "verified";
pub const HF_MODELS_BASE: &str =
    "https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models";

const SILERO_VAD_REMOTE: &str = "silero_vad.onnx.gz";
const SILERO_VAD_GZ_BYTES: u64 = 1_936_861;
const SILERO_VAD_RAW_BYTES: u64 = 2_204_103;
const SILERO_VAD_SHA256: &str =
    "f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31";

#[derive(Debug, Clone, Copy, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelPack {
    pub key: &'static str,
    pub display: &'static str,
    pub languages: &'static str,
    pub asr_remote: &'static str,
    pub asr_gz_bytes: u64,
    pub asr_raw_bytes: u64,
    pub asr_sha256: &'static str,
    pub vad_remote: &'static str,
    pub vad_gz_bytes: u64,
    pub vad_raw_bytes: u64,
    pub vad_sha256: &'static str,
}

pub const CATALOGUE: &[ModelPack] = &[ModelPack {
    key: "tinyasr-pl",
    display: "TinyASR (PL / CS / SK)",
    languages: "pl,cs,sk",
    asr_remote: "pl-cs-sk.tzf.gz",
    asr_gz_bytes: 31_813_763,
    asr_raw_bytes: 39_697_123,
    asr_sha256: "85fe86f3c4dd21c290d8e564def1b3c0b45c92590a39f17baf3205d16189ca84",
    vad_remote: SILERO_VAD_REMOTE,
    vad_gz_bytes: SILERO_VAD_GZ_BYTES,
    vad_raw_bytes: SILERO_VAD_RAW_BYTES,
    vad_sha256: SILERO_VAD_SHA256,
}];

pub fn find_pack(key: &str) -> Option<&'static ModelPack> {
    CATALOGUE.iter().find(|pack| pack.key == key)
}

/// Normalizes quiet microphone audio so Silero VAD and TinyASR see speech at
/// a healthy level (~-3 dBFS peak). Gain is capped at 16x (+24 dB) and skipped
/// when the clip is near-silent (< -50 dBFS peak) so room hiss is never blasted.
pub fn normalize_for_asr(samples: &[f32]) -> Vec<f32> {
    const TARGET_PEAK: f32 = 0.70;
    const MIN_SPEECH_PEAK: f32 = 0.003;
    const MAX_GAIN: f32 = 16.0;

    let peak = samples
        .iter()
        .copied()
        .filter(|s| s.is_finite())
        .map(f32::abs)
        .fold(0.0_f32, f32::max);
    if peak < MIN_SPEECH_PEAK || peak >= TARGET_PEAK {
        return samples.iter().map(|&s| if s.is_finite() { s } else { 0.0 }).collect();
    }
    let gain = (TARGET_PEAK / peak).min(MAX_GAIN);
    samples
        .iter()
        .map(|&s| if s.is_finite() { (s * gain).clamp(-1.0, 1.0) } else { 0.0 })
        .collect()
}

fn optimal_threads(requested: u32) -> usize {
    if requested > 0 {
        return requested as usize;
    }
    let logical = std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(4);
    (logical / 2).clamp(2, 4).min(logical)
}

fn join_words(words: &[tinyasr::Word]) -> String {
    let mut out = String::new();
    for word in words {
        if !out.is_empty() && !word.join {
            out.push(' ');
        }
        out.push_str(&word.text);
    }
    out.trim().to_owned()
}

fn normalize_context_csv(terms_csv: &str) -> String {
    let mut seen = HashSet::new();
    let mut terms = Vec::new();
    for raw in terms_csv.split(',') {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            continue;
        }
        let key = trimmed.to_lowercase();
        if seen.insert(key) {
            terms.push(trimmed);
        }
    }
    terms.join(", ")
}

pub struct LoquaraEngine {
    models: tinyasr::Models,
    language: String,
    context_csv: String,
}

impl LoquaraEngine {
    pub fn load(asr_path: &Path, vad_path: &Path, threads: u32) -> Result<Self, String> {
        let mut models = tinyasr::Models::load_file(asr_path, vad_path)
            .map_err(|e| e.to_owned())?;
        models.set_threads(optimal_threads(threads));
        let language = models
            .langs()
            .first()
            .copied()
            .unwrap_or("pl")
            .to_owned();
        Ok(Self {
            models,
            language,
            context_csv: String::new(),
        })
    }

    pub fn language(&self) -> &str {
        &self.language
    }

    pub fn langs_json(&self) -> String {
        serde_json::to_string(&self.models.langs()).unwrap_or_else(|_| "[]".to_owned())
    }

    pub fn set_language(&mut self, lang: &str) {
        let trimmed = lang.trim();
        let langs = self.models.langs();
        if let Some(found) = langs.iter().find(|c| c.eq_ignore_ascii_case(trimmed)) {
            self.language = (*found).to_owned();
        }
    }

    pub fn set_context(&mut self, terms_csv: &str) {
        self.context_csv = normalize_context_csv(terms_csv);
    }

    pub fn transcribe(&self, samples: &[f32], beam: u32) -> Result<String, String> {
        if samples.is_empty() {
            return Ok(String::new());
        }
        let normalized = normalize_for_asr(samples);
        let beam_width = if beam == 0 {
            tinyasr::DEFAULT_BEAM
        } else {
            beam as usize
        };
        let mut tr = tinyasr::Transcription::new(&self.models, &self.language, beam_width)?;
        if !self.context_csv.is_empty() {
            tr.set_context(
                &[(self.context_csv.as_str(), 1.0)],
                tinyasr::DEFAULT_CONTEXT_SCORE,
            );
        }
        tr.push(&normalized);
        tr.finish();
        let mut words = Vec::new();
        while let Some(chunk) = tr.next() {
            words.extend(chunk);
        }
        Ok(join_words(&words))
    }
}

fn file_sha256(path: &Path) -> Result<String, String> {
    let mut file = fs::File::open(path).map_err(|e| format!("open {}: {e}", path.display()))?;
    let mut hasher = Sha256::new();
    let mut buf = vec![0_u8; 64 * 1024];
    loop {
        let n = file.read(&mut buf).map_err(|e| format!("read {}: {e}", path.display()))?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(hasher.finalize().iter().map(|b| format!("{b:02x}")).collect())
}

fn is_file_valid(path: &Path, expected_len: u64, expected_sha256: &str) -> bool {
    fs::metadata(path).is_ok_and(|m| m.len() == expected_len)
        && file_sha256(path).is_ok_and(|h| h == expected_sha256)
}

fn verified_stamp(pack: &ModelPack) -> String {
    format!("{} {}", pack.asr_sha256, pack.vad_sha256)
}

/// Cheap when the pack was already verified (sizes + stamp); otherwise hashes
/// both files once and records the stamp.
pub fn is_pack_installed(key: &str, dest_dir: &Path) -> bool {
    let Some(pack) = find_pack(key) else {
        return false;
    };
    let asr = dest_dir.join(WEIGHTS_FILE);
    let vad = dest_dir.join(VAD_FILE);
    let has_len = |path: &Path, len: u64| fs::metadata(path).is_ok_and(|m| m.len() == len);
    if !has_len(&asr, pack.asr_raw_bytes) || !has_len(&vad, pack.vad_raw_bytes) {
        return false;
    }
    let stamp_path = dest_dir.join(VERIFIED_FILE);
    let stamp = verified_stamp(pack);
    if fs::read_to_string(&stamp_path).is_ok_and(|s| s == stamp) {
        return true;
    }
    let valid = is_file_valid(&asr, pack.asr_raw_bytes, pack.asr_sha256)
        && is_file_valid(&vad, pack.vad_raw_bytes, pack.vad_sha256);
    if valid {
        let _ = fs::write(&stamp_path, stamp);
    }
    valid
}

fn remove_if_exists(path: &Path) -> Result<(), String> {
    match fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(e) => Err(format!("remove {}: {e}", path.display())),
    }
}

pub fn remove_pack(key: &str, dest_dir: &Path) -> Result<(), String> {
    let _pack = find_pack(key).ok_or_else(|| format!("unknown model pack: {key}"))?;
    let asr = dest_dir.join(WEIGHTS_FILE);
    let vad = dest_dir.join(VAD_FILE);
    for path in [
        asr.clone(),
        asr.with_extension("gz.part"),
        asr.with_extension("part"),
        vad.clone(),
        vad.with_extension("gz.part"),
        vad.with_extension("part"),
        dest_dir.join(VERIFIED_FILE),
    ] {
        remove_if_exists(&path)?;
    }
    Ok(())
}

fn fetch_gunzip_verify(
    url: &str,
    dest: &Path,
    expected_raw_bytes: u64,
    expected_sha256: &str,
    on_bytes: &mut impl FnMut(u64),
) -> Result<(), String> {
    let tmp_gz = dest.with_extension("gz.part");
    let tmp_raw = dest.with_extension("part");

    let result = (|| -> Result<(), String> {
        // Without a read timeout a dropped mobile connection would hang forever.
        let resp = ureq::AgentBuilder::new()
            .timeout_connect(Duration::from_secs(20))
            .timeout_read(Duration::from_secs(30))
            .build()
            .get(url)
            .call()
            .map_err(|e| format!("network error fetching {url}: {e}"))?;
        let mut reader = resp.into_reader();
        let mut gz_file = fs::File::create(&tmp_gz).map_err(|e| format!("create tmp: {e}"))?;
        let mut buf = vec![0_u8; 64 * 1024];
        loop {
            let n = reader.read(&mut buf).map_err(|e| format!("download read: {e}"))?;
            if n == 0 {
                break;
            }
            gz_file.write_all(&buf[..n]).map_err(|e| format!("write tmp: {e}"))?;
            on_bytes(n as u64);
        }
        drop(gz_file);

        let gz_in = fs::File::open(&tmp_gz).map_err(|e| format!("open gz: {e}"))?;
        let mut decoder = GzDecoder::new(gz_in).take(expected_raw_bytes + 1);
        let mut raw_out = fs::File::create(&tmp_raw).map_err(|e| format!("create raw: {e}"))?;
        std::io::copy(&mut decoder, &mut raw_out).map_err(|e| format!("gunzip: {e}"))?;
        drop(raw_out);
        let _ = fs::remove_file(&tmp_gz);

        if !is_file_valid(&tmp_raw, expected_raw_bytes, expected_sha256) {
            return Err(format!("checksum mismatch for {}", dest.display()));
        }
        fs::rename(&tmp_raw, dest).map_err(|e| format!("rename: {e}"))?;
        Ok(())
    })();

    if result.is_err() {
        let _ = fs::remove_file(&tmp_gz);
        let _ = fs::remove_file(&tmp_raw);
    }
    result
}

pub fn download_pack(
    key: &str,
    dest_dir: &Path,
    mut on_progress: impl FnMut(u64, u64),
) -> Result<(), String> {
    let pack = find_pack(key).ok_or_else(|| format!("unknown model pack: {key}"))?;
    fs::create_dir_all(dest_dir).map_err(|e| format!("mkdir {}: {e}", dest_dir.display()))?;
    remove_if_exists(&dest_dir.join(VERIFIED_FILE))?;
    let total = pack.asr_gz_bytes + pack.vad_gz_bytes;
    let mut done = 0_u64;
    on_progress(0, total);

    let asr_dest = dest_dir.join(WEIGHTS_FILE);
    if is_file_valid(&asr_dest, pack.asr_raw_bytes, pack.asr_sha256) {
        done += pack.asr_gz_bytes;
        on_progress(done, total);
    } else {
        let url = format!("{HF_MODELS_BASE}/{}", pack.asr_remote);
        fetch_gunzip_verify(&url, &asr_dest, pack.asr_raw_bytes, pack.asr_sha256, &mut |n| {
            done = (done + n).min(total);
            on_progress(done, total);
        })?;
    }

    let vad_dest = dest_dir.join(VAD_FILE);
    if is_file_valid(&vad_dest, pack.vad_raw_bytes, pack.vad_sha256) {
        done = total;
        on_progress(done, total);
    } else {
        let url = format!("{HF_MODELS_BASE}/{}", pack.vad_remote);
        fetch_gunzip_verify(&url, &vad_dest, pack.vad_raw_bytes, pack.vad_sha256, &mut |n| {
            done = (done + n).min(total);
            on_progress(done, total);
        })?;
    }

    let _ = fs::write(dest_dir.join(VERIFIED_FILE), verified_stamp(pack));
    on_progress(total, total);
    Ok(())
}

// ---------------------------------------------------------------------------
// C-ABI Exports (Swift XCFramework & Android JNI)
// ---------------------------------------------------------------------------

/// A panic must not cross the C ABI: it would abort the whole app.
fn guard<T>(what: &str, f: impl FnOnce() -> Result<T, String>) -> Result<T, String> {
    catch_unwind(AssertUnwindSafe(f)).unwrap_or_else(|payload| {
        let reason = payload
            .downcast_ref::<&str>()
            .map(|s| (*s).to_owned())
            .or_else(|| payload.downcast_ref::<String>().cloned())
            .unwrap_or_else(|| "unknown panic".to_owned());
        Err(format!("{what}: internal error: {reason}"))
    })
}

unsafe fn write_err(err: *mut c_char, err_len: usize, msg: &str) {
    if err.is_null() || err_len == 0 {
        return;
    }
    let bytes = msg.as_bytes();
    // Truncate on a character boundary: callers decode this as UTF-8.
    let mut copy_len = bytes.len().min(err_len - 1);
    while !msg.is_char_boundary(copy_len) {
        copy_len -= 1;
    }
    unsafe {
        ptr::copy_nonoverlapping(bytes.as_ptr(), err as *mut u8, copy_len);
        *err.add(copy_len) = 0;
    }
}

unsafe fn cstr_to_str<'a>(p: *const c_char) -> Option<&'a str> {
    if p.is_null() {
        return None;
    }
    unsafe { CStr::from_ptr(p).to_str().ok() }
}

fn string_to_c(s: String) -> *mut c_char {
    CString::new(s.replace('\0', ""))
        .map(CString::into_raw)
        .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "C" fn loquara_core_version() -> u32 {
    1
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_string_free(s: *mut c_char) {
    if !s.is_null() {
        unsafe {
            drop(CString::from_raw(s));
        }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_engine_load(
    asr_path: *const c_char,
    vad_path: *const c_char,
    threads: u32,
    err: *mut c_char,
    err_len: usize,
) -> *mut LoquaraEngine {
    let (Some(asr), Some(vad)) = (unsafe { cstr_to_str(asr_path) }, unsafe { cstr_to_str(vad_path) })
    else {
        unsafe { write_err(err, err_len, "asr_path or vad_path is null/invalid UTF-8") };
        return ptr::null_mut();
    };
    match guard("load", || LoquaraEngine::load(Path::new(asr), Path::new(vad), threads)) {
        Ok(engine) => Box::into_raw(Box::new(engine)),
        Err(msg) => {
            unsafe { write_err(err, err_len, &msg) };
            ptr::null_mut()
        }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_engine_free(engine: *mut LoquaraEngine) {
    if !engine.is_null() {
        unsafe {
            drop(Box::from_raw(engine));
        }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_engine_get_language(
    engine: *const LoquaraEngine,
) -> *mut c_char {
    if engine.is_null() {
        return ptr::null_mut();
    }
    let lang = unsafe { (*engine).language().to_owned() };
    string_to_c(lang)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_engine_langs_json(
    engine: *const LoquaraEngine,
) -> *mut c_char {
    if engine.is_null() {
        return ptr::null_mut();
    }
    let json = unsafe { (*engine).langs_json() };
    string_to_c(json)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_engine_set_language(
    engine: *mut LoquaraEngine,
    lang: *const c_char,
) {
    if engine.is_null() {
        return;
    }
    if let Some(code) = unsafe { cstr_to_str(lang) } {
        unsafe { (*engine).set_language(code) };
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_engine_set_context(
    engine: *mut LoquaraEngine,
    terms_csv: *const c_char,
) {
    if engine.is_null() {
        return;
    }
    let csv = unsafe { cstr_to_str(terms_csv) }.unwrap_or("");
    unsafe { (*engine).set_context(csv) };
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_engine_transcribe(
    engine: *mut LoquaraEngine,
    samples: *const f32,
    num_samples: usize,
    beam: u32,
    err: *mut c_char,
    err_len: usize,
) -> *mut c_char {
    if engine.is_null() || (samples.is_null() && num_samples > 0) {
        unsafe { write_err(err, err_len, "null engine or samples pointer") };
        return ptr::null_mut();
    }
    let slice = if num_samples == 0 {
        &[]
    } else {
        unsafe { slice::from_raw_parts(samples, num_samples) }
    };
    let engine = unsafe { &*engine };
    match guard("transcribe", || engine.transcribe(slice, beam)) {
        Ok(text) => string_to_c(text),
        Err(msg) => {
            unsafe { write_err(err, err_len, &msg) };
            ptr::null_mut()
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn loquara_models_catalogue_json() -> *mut c_char {
    let json = serde_json::to_string(CATALOGUE).unwrap_or_else(|_| "[]".to_owned());
    string_to_c(json)
}

pub type ProgressCb = Option<unsafe extern "C" fn(user: *mut c_void, downloaded: u64, total: u64)>;

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_model_download(
    model_key: *const c_char,
    dest_dir: *const c_char,
    progress_cb: ProgressCb,
    user: *mut c_void,
    err: *mut c_char,
    err_len: usize,
) -> i32 {
    let (Some(key), Some(dir)) = (unsafe { cstr_to_str(model_key) }, unsafe { cstr_to_str(dest_dir) })
    else {
        unsafe { write_err(err, err_len, "model_key or dest_dir is null/invalid UTF-8") };
        return 0;
    };
    match guard("download", || {
        download_pack(key, Path::new(dir), |done, total| {
            if let Some(cb) = progress_cb {
                unsafe { cb(user, done, total) };
            }
        })
    }) {
        Ok(()) => 1,
        Err(msg) => {
            unsafe { write_err(err, err_len, &msg) };
            0
        }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_model_is_installed(
    model_key: *const c_char,
    dest_dir: *const c_char,
) -> i32 {
    let (Some(key), Some(dir)) = (unsafe { cstr_to_str(model_key) }, unsafe { cstr_to_str(dest_dir) })
    else {
        return 0;
    };
    i32::from(is_pack_installed(key, Path::new(dir)))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn loquara_model_remove(
    model_key: *const c_char,
    dest_dir: *const c_char,
    err: *mut c_char,
    err_len: usize,
) -> i32 {
    let (Some(key), Some(dir)) = (unsafe { cstr_to_str(model_key) }, unsafe { cstr_to_str(dest_dir) })
    else {
        unsafe { write_err(err, err_len, "model_key or dest_dir is null/invalid UTF-8") };
        return 0;
    };
    match remove_pack(key, Path::new(dir)) {
        Ok(()) => 1,
        Err(msg) => {
            unsafe { write_err(err, err_len, &msg) };
            0
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn make_temp_dir(label: &str) -> std::path::PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!(
            "loquara-core-test-{label}-{}-{nanos}",
            std::process::id()
        ));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn normalize_handles_empty_slice() {
        assert!(normalize_for_asr(&[]).is_empty());
    }

    #[test]
    fn normalize_sanitizes_nan_and_inf() {
        let raw = vec![f32::NAN, f32::INFINITY, f32::NEG_INFINITY, 0.1, -0.1];
        let norm = normalize_for_asr(&raw);
        assert_eq!(norm[0], 0.0);
        assert_eq!(norm[1], 0.0);
        assert_eq!(norm[2], 0.0);
        assert!((norm[3] - 0.70).abs() < 1e-5);
        assert!((norm[4] + 0.70).abs() < 1e-5);

        let loud_with_nan = vec![f32::NAN, 0.85, f32::INFINITY];
        let norm_loud = normalize_for_asr(&loud_with_nan);
        assert_eq!(norm_loud, vec![0.0, 0.85, 0.0]);
    }

    #[test]
    fn normalize_boosts_quiet_speech_and_caps_gain() {
        let quiet = vec![0.02_f32, -0.02, 0.01];
        let norm = normalize_for_asr(&quiet);
        let peak = norm.iter().copied().map(f32::abs).fold(0.0_f32, f32::max);
        assert!((peak - 0.32).abs() < 0.01, "expected 16x boost to 0.32, got {peak}");
    }

    #[test]
    fn normalize_hits_target_peak_for_moderate_quiet_speech() {
        let moderate = vec![0.10_f32, -0.05, 0.0];
        let norm = normalize_for_asr(&moderate);
        assert!((norm[0] - 0.70).abs() < 1e-5);
        assert!((norm[1] + 0.35).abs() < 1e-5);
        assert_eq!(norm[2], 0.0);
    }

    #[test]
    fn normalize_leaves_loud_audio_untouched() {
        let loud = vec![0.80_f32, -0.75, 0.25];
        assert_eq!(normalize_for_asr(&loud), loud);
    }

    #[test]
    fn normalize_ignores_dead_silence() {
        let silence = vec![0.0005_f32, -0.0005, 0.0];
        let norm = normalize_for_asr(&silence);
        assert_eq!(norm, silence);
    }

    #[test]
    fn join_words_respects_spacing_and_join_flag() {
        let word = |text: &str, join: bool| tinyasr::Word {
            text: text.to_owned(),
            start: 0.0,
            end: 0.1,
            join,
        };
        let words = vec![
            word("Ala", false),
            word("ma", false),
            word("kota", false),
            word(".", true),
        ];
        assert_eq!(join_words(&words), "Ala ma kota.");
        assert_eq!(join_words(&[]), "");
    }

    #[test]
    fn normalize_context_csv_trims_dedups_and_drops_empty() {
        let input = "  Loquara, , tinyasr , loquara, TINYASR , Kraków, kraków,  ";
        assert_eq!(normalize_context_csv(input), "Loquara, tinyasr, Kraków");
        assert_eq!(normalize_context_csv(" , , "), "");
    }

    #[test]
    fn catalogue_contains_valid_tinyasr_polish_pack() {
        let pack = find_pack("tinyasr-pl").unwrap();
        assert_eq!(pack.asr_sha256.len(), 64);
        assert!(pack.asr_sha256.chars().all(|c| c.is_ascii_hexdigit() && !c.is_ascii_uppercase()));
        assert_eq!(pack.vad_sha256.len(), 64);
        assert!(pack.vad_sha256.chars().all(|c| c.is_ascii_hexdigit() && !c.is_ascii_uppercase()));

        let json = serde_json::to_string(CATALOGUE).unwrap();
        let parsed: serde_json::Value = serde_json::from_str(&json).unwrap();
        let arr = parsed.as_array().unwrap();
        assert!(!arr.is_empty());
        assert_eq!(arr[0]["key"], "tinyasr-pl");
        assert_eq!(arr[0]["asrRemote"], "pl-cs-sk.tzf.gz");
        assert_eq!(arr[0]["vadRemote"], SILERO_VAD_REMOTE);
    }

    #[test]
    fn file_validation_and_remove_pack_work_with_tempdir() {
        let dir = make_temp_dir("files");
        let path = dir.join("sample.bin");
        let content = b"loquara";
        fs::write(&path, content).unwrap();
        let expected_sha: String = Sha256::digest(content)
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect();

        assert!(is_file_valid(&path, content.len() as u64, &expected_sha));
        assert!(!is_file_valid(&path, content.len() as u64 + 1, &expected_sha));
        assert!(!is_file_valid(&path, content.len() as u64, "deadbeef"));

        // remove_pack removes weights, vad, and stale .part files
        let asr = dir.join(WEIGHTS_FILE);
        let vad = dir.join(VAD_FILE);
        let asr_part = asr.with_extension("gz.part");
        let vad_part = vad.with_extension("part");
        for f in [&asr, &vad, &asr_part, &vad_part] {
            fs::write(f, b"tmp").unwrap();
        }
        fs::write(dir.join(VERIFIED_FILE), b"stale").unwrap();
        assert!(!is_pack_installed("tinyasr-pl", &dir));
        assert!(remove_pack("unknown-pack", &dir).is_err());
        remove_pack("tinyasr-pl", &dir).unwrap();
        for f in [&asr, &vad, &asr_part, &vad_part] {
            assert!(!f.exists(), "expected {} to be removed", f.display());
        }
        assert!(!dir.join(VERIFIED_FILE).exists());
        // Idempotent when already removed
        remove_pack("tinyasr-pl", &dir).unwrap();

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn verified_stamp_never_hides_truncated_files() {
        let dir = make_temp_dir("stamp");
        let pack = find_pack("tinyasr-pl").unwrap();
        fs::write(dir.join(VERIFIED_FILE), verified_stamp(pack)).unwrap();
        assert!(!is_pack_installed(pack.key, &dir));
        fs::write(dir.join(WEIGHTS_FILE), b"short").unwrap();
        fs::write(dir.join(VAD_FILE), b"short").unwrap();
        assert!(!is_pack_installed(pack.key, &dir));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn guard_turns_panics_into_errors() {
        let err = guard::<()>("transcribe", || panic!("boom")).unwrap_err();
        assert_eq!(err, "transcribe: internal error: boom");
        assert_eq!(guard("ok", || Ok(7)), Ok(7));
    }

    #[test]
    fn write_err_truncates_on_char_boundary() {
        let mut buf = [0x7f_u8; 4];
        unsafe { write_err(buf.as_mut_ptr() as *mut c_char, buf.len(), "aąż") };
        assert_eq!(CStr::from_bytes_until_nul(&buf).unwrap().to_str().unwrap(), "aą");
    }

    #[test]
    fn c_abi_null_safety_and_catalogue_roundtrip() {
        assert_eq!(loquara_core_version(), 1);

        unsafe {
            loquara_string_free(ptr::null_mut());
            loquara_engine_free(ptr::null_mut());
            assert!(loquara_engine_get_language(ptr::null()).is_null());
            assert!(loquara_engine_langs_json(ptr::null()).is_null());
            loquara_engine_set_language(ptr::null_mut(), ptr::null());
            loquara_engine_set_context(ptr::null_mut(), ptr::null());

            let mut err = [0_u8; 128];
            let res = loquara_engine_transcribe(
                ptr::null_mut(),
                ptr::null(),
                0,
                0,
                err.as_mut_ptr() as *mut c_char,
                err.len(),
            );
            assert!(res.is_null());
            assert_ne!(err[0], 0);

            assert_eq!(loquara_model_is_installed(ptr::null(), ptr::null()), 0);

            let mut rm_err = [0_u8; 128];
            assert_eq!(
                loquara_model_remove(
                    ptr::null(),
                    ptr::null(),
                    rm_err.as_mut_ptr() as *mut c_char,
                    rm_err.len(),
                ),
                0
            );
            assert_ne!(rm_err[0], 0);

            let ptr_json = loquara_models_catalogue_json();
            assert!(!ptr_json.is_null());
            let json = CStr::from_ptr(ptr_json).to_str().unwrap().to_owned();
            loquara_string_free(ptr_json);
            let parsed: serde_json::Value = serde_json::from_str(&json).unwrap();
            assert!(parsed.is_array());
            assert!(json.contains("tinyasr-pl"));
        }
    }
}
