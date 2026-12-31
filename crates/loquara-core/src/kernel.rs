//! Choosing the engine's kernel: the matrix unit of new Apple processors where a check finds it right and faster.

use std::fs::{self, File};
use std::io::Write;
use std::path::{Path, PathBuf};

use tinyasr::{KernelReport, KernelTrial, choose_kernel};

use crate::recognizer::default_threads;

/// A file that is there while the check runs. When the app is gone before the check ends, the file
/// stays, and the kernel is not tried again by the same version of the app and the system.
struct Mark<'a> {
    file: PathBuf,
    version: &'a str,
}

impl Mark<'_> {
    fn write(&self) -> std::io::Result<()> {
        let mut file = File::create(&self.file)?;
        file.write_all(self.version.as_bytes())?;
        file.sync_all()
    }
}

impl KernelTrial for Mark<'_> {
    fn begin(&mut self) -> bool {
        let left = fs::read(&self.file).is_ok_and(|v| v == self.version.as_bytes());
        !left && self.write().is_ok()
    }

    fn end(&mut self) {
        // Left behind, it only keeps the kernel from being tried: slower, never wrong.
        let _ = fs::remove_file(&self.file);
    }
}

/// Runs the check once per process, for all recognizers. `folder` must exist and belong to this
/// process alone; `version` names the app and the system.
pub fn choose(folder: &Path, version: &str) -> KernelReport {
    let file = folder.join("kernel-check");
    choose_kernel(default_threads(), &mut Mark { file, version })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_check_that_did_not_end_is_not_repeated_by_the_same_version() {
        let dir = tempfile::tempdir().unwrap();
        let mark = |version| Mark {
            file: dir.path().join("kernel-check"),
            version,
        };
        assert!(mark("1").begin());
        assert!(!mark("1").begin());
        assert!(mark("2").begin());
        mark("2").end();
        assert!(mark("2").begin());
    }

    #[test]
    fn no_check_without_a_mark() {
        let file = PathBuf::from("no such folder/kernel-check");
        assert!(!Mark { file, version: "1" }.begin());
    }

    #[test]
    fn says_what_was_chosen() {
        let dir = tempfile::tempdir().unwrap();
        let line = choose(dir.path(), "1").to_string();
        assert!(line.starts_with("tinyasr kernel: "), "{line}");
        assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 0);
    }
}
