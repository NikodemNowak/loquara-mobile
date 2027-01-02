//! Shared offline speech-to-text core for Loquara (iOS and Android).
//!
//! Wraps Telegram's TinyASR and adds what both apps need:
//! - a catalogue of downloadable language packs, verified with SHA-256 ([`catalogue`], [`store`]),
//! - language detection and automatic switching between installed packs ([`recognizer`]),
//! - recognition while somebody speaks ([`stream`]),
//! - conditioning of quiet and far speech, and advice on how to be heard better ([`audio`]),
//! - a small C ABI (`include/loquara_core.h`) used from Swift and JNI ([`ffi`]).

#![deny(unsafe_op_in_unsafe_fn)]

pub mod audio;
pub mod catalogue;
pub mod ffi;
pub mod kernel;
#[cfg(target_vendor = "apple")]
mod mapped;
mod packs;
pub mod recognizer;
pub mod store;
pub mod stream;
mod switch;
