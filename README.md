# Loquara Mobile (iOS + Android)

Offline, ultra-lightweight voice dictation powered by **Telegram TinyASR** (`pl-cs-sk`, ~30 MiB compressed, zero cloud, zero cost).

## Architecture

- **`crates/loquara-core/`** — Shared Rust core (`tinyasr` + live recognition while you speak + conditioning of quiet speech + native BPE context biasing from vocabulary + `.gz` model downloader with SHA-256 verification + C-ABI `include/loquara_core.h`).
- **`android/`** — Kotlin + Jetpack Compose + Material 3:
  - `DictationService` (`ForegroundService`, `microphone` type for Android 14/15/16)
  - `LoquaraImeService` (`InputMethodService` voice bar with idempotent paste + back-to-keyboard button)
  - `LoquaraTileService` (Quick Settings Tile for one-tap background dictation)
- **`ios/`** — SwiftUI + XcodeGen (`project.yml`):
  - `Loquara` (main app, `AVAudioEngine` 16 kHz capture, `AVAudioSession` background audio, `AppIntent` for Action Button / Shortcuts)
  - `LoquaraKeyboard` (Keyboard Extension using `App Group` + Darwin notifications + idempotent one-time `insertText`)
  - `LoquaraWidget` (`Live Activity` / Dynamic Island + iOS 18 `ControlWidget` for Control Center / Lock Screen / Action Button)

## How Loquara beats Superwhisper on mobile

- **No duplicate/triple pastes**: monotonic `utterance_id` + `consumed` flag in shared state guarantees every transcript is inserted at most once.
- **Quiet-mic fix built in**: the gain follows the loudness of speech (up to `+40 dB`), not clicks or background noise, and rumble below `60 Hz` is removed.
- **Tiny footprint**: ~30 MiB Polish/Czech/Slovak model pack (`~40 MiB` unpacked) instead of hundreds of MB for Whisper.
- **Always in clipboard & history**: every finished dictation is copied to the system clipboard and stored locally with `durationMs` and `decodeMs`.

## Building without a Mac (GitHub Actions)

- **Android**: Push to GitHub → Actions → **Build Android APK** → download `Loquara-Android-APK`.
- **iOS**: Push to GitHub → Actions → **Build iOS Unsigned IPA (Sideloadly)** → download `Loquara-unsigned.ipa` and install via **Sideloadly** (refresh weekly with free Apple ID, or add Apple Developer certs for TestFlight).

## License

Loquara Mobile is licensed under the [Apache License 2.0](LICENSE). The Loquara name and logo are not covered by the license.

Speech recognition uses [TinyASR](https://github.com/dkaraush/tinyasr) and the [TinyASR models](https://huggingface.co/TelegramMessenger/TinyASR) (Apache-2.0). The models are downloaded at first run and are not part of this repository.
