//! Language packs on disk: `<root>/<pack>/model.tzf` and files shared by all packs in
//! `<root>/shared/`.

use std::fmt;
use std::fs;
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::time::Duration;

use flate2::read::GzDecoder;
use sha2::{Digest, Sha256};

use crate::catalogue::{LANGUAGE_ID, ModelPack, PACKS, PARAGRAPHS, RemoteFile, VAD, find_pack};

/// Why a pack could not be downloaded or removed.
#[derive(Debug)]
pub enum StoreError {
    UnknownPack,
    /// The progress callback asked to stop.
    Cancelled,
    Network(String),
    Storage(io::Error),
    /// The server sent something else than the expected file.
    Corrupted,
}

impl fmt::Display for StoreError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::UnknownPack => f.write_str("unknown language pack"),
            Self::Cancelled => f.write_str("cancelled"),
            Self::Network(reason) => write!(f, "network error: {reason}"),
            Self::Storage(reason) => write!(f, "storage error: {reason}"),
            Self::Corrupted => f.write_str("downloaded file is corrupted"),
        }
    }
}

impl std::error::Error for StoreError {}

impl From<io::Error> for StoreError {
    fn from(error: io::Error) -> Self {
        Self::Storage(error)
    }
}

const BUFFER: usize = 64 * 1024;

/// Paths of all files needed to recognize speech with one pack.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PackFiles {
    pub model: PathBuf,
    pub vad: PathBuf,
    pub language_id: PathBuf,
    pub paragraphs: PathBuf,
}

pub fn pack_files(root: &Path, pack: &ModelPack) -> PackFiles {
    let shared = root.join("shared");
    PackFiles {
        model: root.join(pack.key).join("model.tzf"),
        vad: shared.join("silero_vad.onnx"),
        language_id: shared.join("tinylid.bin"),
        paragraphs: shared.join("tinypar.tpar"),
    }
}

fn wanted(root: &Path, pack: &'static ModelPack) -> [(&'static RemoteFile, PathBuf); 4] {
    let files = pack_files(root, pack);
    [
        (&pack.model, files.model),
        (&VAD, files.vad),
        (&LANGUAGE_ID, files.language_id),
        (&PARAGRAPHS, files.paragraphs),
    ]
}

/// The packs that are complete and verified.
pub fn installed(root: &Path) -> Vec<&'static ModelPack> {
    PACKS
        .iter()
        .filter(|pack| wanted(root, pack).iter().all(|(f, path)| is_ready(f, path)))
        .collect()
}

/// Downloads what the pack is still missing. `on_progress(done, total)` gets compressed bytes and
/// returns `false` to stop, which fails with [`StoreError::Cancelled`].
pub fn download(
    root: &Path,
    key: &str,
    mut on_progress: impl FnMut(u64, u64) -> bool,
) -> Result<(), StoreError> {
    let pack = find_pack(key).ok_or(StoreError::UnknownPack)?;
    let missing: Vec<_> = wanted(root, pack)
        .into_iter()
        .filter(|(file, path)| !is_ready(file, path))
        .collect();
    let total = missing.iter().map(|(file, _)| file.gz_bytes).sum();
    let mut done = 0;
    if !on_progress(0, total) {
        return Err(StoreError::Cancelled);
    }
    for (file, path) in missing {
        fetch(file, &path, &mut |bytes| {
            done += bytes;
            on_progress(done.min(total), total)
        })?;
    }
    Ok(())
}

/// Deletes the pack's model. Shared files stay for the other packs.
pub fn remove(root: &Path, key: &str) -> Result<(), StoreError> {
    let pack = find_pack(key).ok_or(StoreError::UnknownPack)?;
    match fs::remove_dir_all(root.join(pack.key)) {
        Err(e) if e.kind() != io::ErrorKind::NotFound => Err(e.into()),
        _ => Ok(()),
    }
}

fn with_suffix(path: &Path, suffix: &str) -> PathBuf {
    let mut name = path.as_os_str().to_owned();
    name.push(suffix);
    name.into()
}

/// Written after a full checksum, so launches do not hash tens of megabytes again.
fn stamp(path: &Path) -> PathBuf {
    with_suffix(path, ".verified")
}

fn is_ready(file: &RemoteFile, path: &Path) -> bool {
    if fs::metadata(path).map(|m| m.len()).ok() != Some(file.raw_bytes) {
        return false;
    }
    if fs::read_to_string(stamp(path)).is_ok_and(|s| s == file.sha256) {
        return true;
    }
    let valid = sha256(path).is_ok_and(|hash| hash == file.sha256);
    if valid {
        // Without the stamp the next launch only repeats the checksum.
        fs::write(stamp(path), file.sha256).ok();
    }
    valid
}

fn sha256(path: &Path) -> io::Result<String> {
    let mut hasher = Sha256::new();
    io::copy(&mut fs::File::open(path)?, &mut hasher)?;
    Ok(hasher
        .finalize()
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect())
}

fn fetch(
    file: &RemoteFile,
    path: &Path,
    on_bytes: &mut impl FnMut(u64) -> bool,
) -> Result<(), StoreError> {
    // Without a read timeout a dropped mobile connection would hang forever.
    let response = ureq::AgentBuilder::new()
        .timeout_connect(Duration::from_secs(20))
        .timeout_read(Duration::from_secs(30))
        .build()
        .get(&file.url())
        .call()
        .map_err(|e| StoreError::Network(e.to_string()))?;
    let part = with_suffix(path, ".part");
    let result = unpack(response.into_reader(), file, &part, on_bytes)
        .and_then(|()| Ok(fs::rename(&part, path)?))
        .and_then(|()| Ok(fs::write(stamp(path), file.sha256)?));
    if result.is_err() {
        fs::remove_file(&part).ok();
    }
    result
}

/// Unpacks and verifies while downloading, so the compressed file is never stored.
fn unpack(
    source: impl Read,
    file: &RemoteFile,
    part: &Path,
    on_bytes: &mut impl FnMut(u64) -> bool,
) -> Result<(), StoreError> {
    if let Some(dir) = part.parent() {
        fs::create_dir_all(dir)?;
    }
    let mut cancelled = false;
    let counted = CountingReader {
        inner: source,
        on_bytes,
        cancelled: &mut cancelled,
    };
    // One byte over the limit is enough to notice a file that is too long.
    let mut reader = GzDecoder::new(counted).take(file.raw_bytes + 1);
    let mut out = fs::File::create(part)?;
    let mut hasher = Sha256::new();
    let mut buffer = vec![0; BUFFER];
    let outcome = loop {
        match reader.read(&mut buffer) {
            Ok(0) => break Ok(()),
            Ok(n) => {
                let piece = buffer.get(..n).unwrap_or_default();
                hasher.update(piece);
                out.write_all(piece)?;
            }
            Err(e) if is_bad_gzip(&e) => break Err(StoreError::Corrupted),
            Err(e) => break Err(StoreError::Network(e.to_string())),
        }
    };
    drop(reader);
    if cancelled {
        return Err(StoreError::Cancelled);
    }
    outcome?;
    out.sync_all()?;
    let hash: String = hasher
        .finalize()
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect();
    if hash == file.sha256 {
        Ok(())
    } else {
        Err(StoreError::Corrupted)
    }
}

fn is_bad_gzip(error: &io::Error) -> bool {
    matches!(
        error.kind(),
        io::ErrorKind::InvalidInput | io::ErrorKind::InvalidData
    )
}

struct CountingReader<'a, R, F> {
    inner: R,
    on_bytes: &'a mut F,
    cancelled: &'a mut bool,
}

impl<R: Read, F: FnMut(u64) -> bool> Read for CountingReader<'_, R, F> {
    fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
        let n = self.inner.read(buffer)?;
        if n > 0 && !(self.on_bytes)(n as u64) {
            *self.cancelled = true;
            return Err(io::Error::other("cancelled"));
        }
        Ok(n)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use flate2::{Compression, write::GzEncoder};
    use proptest::prelude::*;
    use std::sync::Mutex;

    fn gzip(content: &[u8]) -> Vec<u8> {
        let mut encoder = GzEncoder::new(Vec::new(), Compression::default());
        encoder.write_all(content).unwrap();
        encoder.finish().unwrap()
    }

    fn remote(content: &[u8]) -> RemoteFile {
        let hash: String = Sha256::digest(content)
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect();
        // Kept in sight, so that a search for leaks does not take it for one.
        static HASHES: Mutex<Vec<&str>> = Mutex::new(Vec::new());
        let hash: &str = hash.leak();
        HASHES.lock().unwrap().push(hash);
        RemoteFile {
            remote: "test.gz",
            gz_bytes: 0,
            raw_bytes: content.len() as u64,
            sha256: hash,
        }
    }

    #[test]
    fn unpacks_and_reports_every_compressed_byte() {
        let dir = tempfile::tempdir().unwrap();
        let content = b"loquara".repeat(50_000);
        let gz = gzip(&content);
        let path = dir.path().join("new/model.part");
        let mut seen = 0;
        unpack(gz.as_slice(), &remote(&content), &path, &mut |n| {
            seen += n;
            true
        })
        .unwrap();
        assert_eq!(seen, gz.len() as u64);
        assert_eq!(fs::read(path).unwrap(), content);
    }

    #[test]
    fn rejects_damaged_oversized_and_truncated_downloads() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("model.part");
        let file = remote(b"expected");
        let gz = gzip(b"expected");
        for body in [
            gzip(b"tampered"),
            gzip(b"expected and more"),
            gz[..gz.len() - 9].to_vec(),
            b"<html>".to_vec(),
        ] {
            assert!(unpack(body.as_slice(), &file, &path, &mut |_| true).is_err());
        }
    }

    proptest! {
        #![proptest_config(ProptestConfig { failure_persistence: None, ..ProptestConfig::default() })]

        /// Wherever a download is damaged, nothing wrong is accepted.
        #[test]
        fn accepts_only_the_expected_content(at in any::<prop::sample::Index>(), flip in 1_u8.., cut in any::<bool>()) {
            let dir = tempfile::tempdir().unwrap();
            let path = dir.path().join("model.part");
            let content = b"loquara".repeat(20);
            let mut body = gzip(&content);
            let at = at.index(body.len());
            if cut { body.truncate(at) } else { body[at] ^= flip }
            if unpack(body.as_slice(), &remote(&content), &path, &mut |_| true).is_ok() {
                prop_assert_eq!(fs::read(&path).unwrap(), content);
            }
        }
    }

    #[test]
    fn stops_when_the_callback_says_so() {
        let dir = tempfile::tempdir().unwrap();
        let file = remote(b"expected");
        let gz = gzip(b"expected");
        let result = unpack(
            gz.as_slice(),
            &file,
            &dir.path().join("m.part"),
            &mut |_| false,
        );
        assert!(matches!(result, Err(StoreError::Cancelled)));
    }

    #[test]
    fn readiness_needs_the_right_content_not_only_the_stamp() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("model.tzf");
        let file = remote(b"loquara");
        assert!(!is_ready(&file, &path));
        fs::write(&path, b"L0QUARA").unwrap();
        assert!(!is_ready(&file, &path), "wrong content");
        fs::write(&path, b"loquara").unwrap();
        assert!(is_ready(&file, &path));
        assert!(stamp(&path).is_file());
        fs::write(&path, b"loq").unwrap();
        assert!(!is_ready(&file, &path), "truncated after verification");
    }

    #[test]
    fn removing_a_pack_keeps_shared_files() {
        let dir = tempfile::tempdir().unwrap();
        let files = pack_files(dir.path(), find_pack("pl-cs-sk").unwrap());
        for path in [&files.model, &files.vad] {
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(path, b"x").unwrap();
        }
        assert!(installed(dir.path()).is_empty());
        remove(dir.path(), "pl-cs-sk").unwrap();
        assert!(!files.model.exists());
        assert!(files.vad.exists());
        remove(dir.path(), "pl-cs-sk").expect("removing twice is fine");
        assert!(remove(dir.path(), "../shared").is_err());
    }
}
