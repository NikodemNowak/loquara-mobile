# Loquara for iOS and Android

Speak anywhere, get text. Private dictation that runs entirely on your own phone.

Speech is recognized on the device and is never sent anywhere: no account, no ads, no analytics. The internet is used only to download a language, 30–40 MB each. About 75 are available.

**Coming soon.** The apps work and the code is all here; the first release is being finished. · [Loquara for Windows, macOS and Linux](https://github.com/NikodemNowak/loquara)

- **Android**: a keyboard that listens, the app with your notes, and a Quick Settings tile.
- **iOS**: a keyboard that listens, the app with your notes, the Action Button, Control Center and Live Activities. Loquara is not in the App Store; build it yourself or sideload the unsigned IPA.

## What is where

- `crates/loquara-core`: the recognition core in Rust, shared by the phones and the desktop app: live recognition, quiet speech, vocabulary, and downloads checked against their SHA-256.
- `android`: Kotlin and Jetpack Compose.
- `ios`: SwiftUI, a project made by XcodeGen from `project.yml`.
- `i18n`: the texts of the interface.

## Build

The **Build iOS Unsigned IPA (Sideloadly)** and **Build Android APK** workflows build both apps on GitHub, also in a fork; no Mac is needed.

## License

[Apache License 2.0](LICENSE). The Loquara name and logo are not covered by it.

Speech is recognized by [TinyASR](https://github.com/dkaraush/tinyasr) and the [TinyASR models](https://huggingface.co/TelegramMessenger/TinyASR) by Telegram (Apache-2.0), downloaded by the app and not part of this repository.
