//! Language packs on disk: `<root>/<pack>/model.tzf` and files shared by all packs in
//! `<root>/shared/`.

use std::fmt;
use std::fs;
use std::io::{self, BufReader, Read, Seek, SeekFrom, Write};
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
/// Before a lost connection is opened again.
const PAUSE: Duration = Duration::from_secs(1);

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

/// Downloads what the pack is still missing, and goes on where an interrupted download stopped, even
/// one of an earlier process. `on_progress(done, total)` gets compressed bytes and returns `false` to
/// stop, which fails with [`StoreError::Cancelled`] and forgets what has arrived.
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
    let mut before = 0;
    for (file, path) in missing {
        fetch(file, &file.url(), &path, &mut |received| {
            on_progress(before + received, total)
        })?;
        before += file.gz_bytes;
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

/// `on_received` gets how much of the compressed file is there, including what came earlier.
fn fetch(
    file: &RemoteFile,
    url: &str,
    path: &Path,
    on_received: &mut impl FnMut(u64) -> bool,
) -> Result<(), StoreError> {
    if let Some(dir) = path.parent() {
        fs::create_dir_all(dir)?;
    }
    let compressed = with_suffix(path, ".gz.part");
    let part = with_suffix(path, ".part");
    let goes_on = compressed.exists();
    let result = receive(file, url, &compressed, on_received)
        .and_then(|()| unpack(BufReader::new(fs::File::open(&compressed)?), file, &part))
        .and_then(|()| Ok(fs::rename(&part, path)?))
        .and_then(|()| Ok(fs::write(stamp(path), file.sha256)?));
    // Only a lost connection can go on. A full disk needs the space back.
    if !matches!(result, Err(StoreError::Network(_))) {
        fs::remove_file(&compressed).ok();
    }
    if result.is_err() {
        fs::remove_file(&part).ok();
    }
    match result {
        // Perhaps only what waited on the disk was damaged.
        Err(StoreError::Corrupted) if goes_on => fetch(file, url, path, on_received),
        result => result,
    }
}

/// Completes the compressed file. Tries again for as long as every connection brings something.
fn receive(
    file: &RemoteFile,
    url: &str,
    path: &Path,
    on_received: &mut impl FnMut(u64) -> bool,
) -> Result<(), StoreError> {
    let mut out = fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(path)?;
    let mut received = out.seek(SeekFrom::End(0))?;
    if !on_received(received.min(file.gz_bytes)) {
        return Err(StoreError::Cancelled);
    }
    while received < file.gz_bytes {
        let before = received;
        let result = receive_rest(file, url, &mut out, &mut received, on_received);
        match result {
            Ok(()) | Err(StoreError::Network(_)) if received > before => {
                if received < file.gz_bytes {
                    std::thread::sleep(PAUSE);
                }
            }
            Ok(()) => return Err(StoreError::Network("nothing arrived".to_owned())),
            Err(error) => return Err(error),
        }
    }
    out.sync_all()?;
    Ok(())
}

/// Appends what one connection brings.
fn receive_rest(
    file: &RemoteFile,
    url: &str,
    out: &mut fs::File,
    received: &mut u64,
    on_received: &mut impl FnMut(u64) -> bool,
) -> Result<(), StoreError> {
    let network = |e: &dyn fmt::Display| StoreError::Network(e.to_string());
    // Without a read timeout a dropped mobile connection would hang forever.
    let request = ureq::AgentBuilder::new()
        .timeout_connect(Duration::from_secs(20))
        .timeout_read(Duration::from_secs(30))
        .build()
        .get(url)
        .set("Accept-Encoding", "identity")
        .set("Range", &format!("bytes={received}-"));
    let response = request.call().map_err(|e| network(&e))?;
    let is_rest = response.status() == 206
        && response
            .header("Content-Range")
            .is_some_and(|range| range.starts_with(&format!("bytes {received}-")));
    if !is_rest {
        // The server sends the whole file.
        out.set_len(0)?;
        out.seek(SeekFrom::Start(0))?;
        *received = 0;
    }
    let mut reader = response.into_reader().take(file.gz_bytes - *received);
    let mut buffer = vec![0; BUFFER];
    loop {
        let n = reader.read(&mut buffer).map_err(|e| network(&e))?;
        if n == 0 {
            return Ok(());
        }
        out.write_all(buffer.get(..n).unwrap_or_default())?;
        *received += n as u64;
        if !on_received(*received) {
            return Err(StoreError::Cancelled);
        }
    }
}

/// Unpacks and verifies.
fn unpack(source: impl Read, file: &RemoteFile, part: &Path) -> Result<(), StoreError> {
    // One byte over the limit is enough to notice a file that is too long.
    let mut reader = GzDecoder::new(source).take(file.raw_bytes + 1);
    let mut out = fs::File::create(part)?;
    let mut hasher = Sha256::new();
    let mut buffer = vec![0; BUFFER];
    loop {
        match reader.read(&mut buffer) {
            Ok(0) => break,
            Ok(n) => {
                let piece = buffer.get(..n).unwrap_or_default();
                hasher.update(piece);
                out.write_all(piece)?;
            }
            Err(e) if is_bad_gzip(&e) => return Err(StoreError::Corrupted),
            Err(e) => return Err(e.into()),
        }
    }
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
        io::ErrorKind::InvalidInput | io::ErrorKind::InvalidData | io::ErrorKind::UnexpectedEof
    )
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
            gz_bytes: gzip(content).len() as u64,
            raw_bytes: content.len() as u64,
            sha256: hash,
        }
    }

    /// Serves the content over HTTP, with one answer after the other: how many bytes of the body come
    /// before the connection is lost. Returns the address and what was asked for.
    fn serve(
        body: Vec<u8>,
        answers: Vec<usize>,
        knows_ranges: bool,
    ) -> (String, std::sync::mpsc::Receiver<usize>) {
        use std::io::{BufRead, BufReader};
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}/test.gz", listener.local_addr().unwrap());
        let (asked, requests) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            for length in answers {
                let (mut stream, _) = listener.accept().unwrap();
                let mut from = 0;
                for line in BufReader::new(stream.try_clone().unwrap()).lines() {
                    let line = line.unwrap().to_lowercase();
                    if let Some(range) = line.strip_prefix("range: bytes=") {
                        from = range.trim_end_matches('-').parse().unwrap();
                    }
                    if line.is_empty() {
                        break;
                    }
                }
                asked.send(from).unwrap();
                let (status, from) = if knows_ranges {
                    ("206 Partial Content", from)
                } else {
                    ("200 OK", 0)
                };
                let end = body.len();
                let head = format!(
                    "HTTP/1.1 {status}\r\nContent-Length: {}\r\nContent-Range: bytes {from}-{}/{end}\r\nConnection: close\r\n\r\n",
                    end - from,
                    end - 1
                );
                stream.write_all(head.as_bytes()).unwrap();
                stream
                    .write_all(&body[from..(from + length).min(end)])
                    .unwrap();
            }
        });
        (url, requests)
    }

    /// Something gzip cannot make much smaller.
    fn noise(length: usize) -> Vec<u8> {
        let mut state = 1_u32;
        std::iter::repeat_with(|| {
            state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            (state >> 24) as u8
        })
        .take(length)
        .collect()
    }

    #[test]
    fn a_lost_connection_goes_on_from_there() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("new/model.tzf");
        let content = noise(300_000);
        let gz = gzip(&content);
        let file = remote(&content);
        let (url, asked) = serve(gz.clone(), vec![100_000, 50_000, gz.len()], true);
        let mut seen = vec![];
        fetch(&file, &url, &path, &mut |n| {
            seen.push(n);
            true
        })
        .unwrap();
        assert_eq!(asked.iter().collect::<Vec<_>>(), [0, 100_000, 150_000]);
        assert!(seen.is_sorted());
        assert_eq!(seen.last(), Some(&(gz.len() as u64)));
        assert_eq!(fs::read(&path).unwrap(), content);
        assert!(is_ready(&file, &path));
        assert_eq!(fs::read_dir(path.parent().unwrap()).unwrap().count(), 2);
    }

    #[test]
    fn another_process_goes_on_from_there() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("model.tzf");
        let content = noise(300_000);
        let gz = gzip(&content);
        let file = remote(&content);
        // Nothing more arrives, so it gives up and keeps what is there.
        let (url, _asked) = serve(gz.clone(), vec![100_000, 0], true);
        let result = fetch(&file, &url, &path, &mut |_| true);
        assert!(matches!(result, Err(StoreError::Network(_))), "{result:?}");

        let (url, asked) = serve(gz.clone(), vec![gz.len()], true);
        let mut first = None;
        fetch(&file, &url, &path, &mut |n| {
            first.get_or_insert(n);
            true
        })
        .unwrap();
        assert_eq!(first, Some(100_000));
        assert_eq!(asked.recv(), Ok(100_000));
        assert_eq!(fs::read(&path).unwrap(), content);
    }

    #[test]
    fn begins_anew_when_the_server_sends_everything_again() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("model.tzf");
        let content = noise(300_000);
        let gz = gzip(&content);
        fs::write(with_suffix(&path, ".gz.part"), &gz[..70_000]).unwrap();
        let (url, _asked) = serve(gz.clone(), vec![gz.len()], false);
        fetch(&remote(&content), &url, &path, &mut |_| true).unwrap();
        assert_eq!(fs::read(&path).unwrap(), content);
    }

    #[test]
    fn a_damaged_beginning_is_downloaded_again() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("model.tzf");
        let content = noise(300_000);
        let gz = gzip(&content);
        // As long as the whole file, too long, or only a beginning.
        for length in [gz.len(), gz.len() + 5, 1000] {
            fs::write(with_suffix(&path, ".gz.part"), vec![7; length]).unwrap();
            let (url, _asked) = serve(gz.clone(), vec![gz.len(); 2], true);
            fetch(&remote(&content), &url, &path, &mut |_| true).unwrap();
            assert_eq!(fs::read(&path).unwrap(), content);
        }
    }

    #[test]
    fn a_damaged_download_and_a_cancelled_one_leave_nothing() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("model.tzf");
        let content = noise(300_000);
        let gz = gzip(&content);
        let (url, _asked) = serve(vec![7; gz.len()], vec![gz.len()], true);
        let result = fetch(&remote(&content), &url, &path, &mut |_| true);
        assert!(matches!(result, Err(StoreError::Corrupted)), "{result:?}");
        assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 0);

        let (url, _asked) = serve(gz.clone(), vec![gz.len()], true);
        let result = fetch(&remote(&content), &url, &path, &mut |n| n < 100_000);
        assert!(matches!(result, Err(StoreError::Cancelled)), "{result:?}");
        assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 0);
    }

    #[test]
    fn says_when_there_is_no_connection() {
        let dir = tempfile::tempdir().unwrap();
        let file = remote(b"expected");
        // Nobody listens there any more.
        let (url, _asked) = serve(vec![], vec![], true);
        std::thread::sleep(Duration::from_millis(50));
        let result = fetch(&file, &url, &dir.path().join("m"), &mut |_| true);
        assert!(matches!(result, Err(StoreError::Network(_))), "{result:?}");
    }

    #[test]
    fn rejects_damaged_oversized_and_truncated_files() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("model.part");
        let file = remote(b"expected");
        let gz = gzip(b"expected");
        unpack(gz.as_slice(), &file, &path).unwrap();
        for body in [
            gzip(b"tampered"),
            gzip(b"expected and more"),
            gz[..gz.len() - 9].to_vec(),
            b"<html>".to_vec(),
        ] {
            let result = unpack(body.as_slice(), &file, &path);
            assert!(matches!(result, Err(StoreError::Corrupted)), "{result:?}");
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
            if unpack(body.as_slice(), &remote(&content), &path).is_ok() {
                prop_assert_eq!(fs::read(&path).unwrap(), content);
            }
        }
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
