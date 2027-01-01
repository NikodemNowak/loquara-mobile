<p align="center"><img src="https://raw.githubusercontent.com/NikodemNowak/loquara/main/native/ui/icons/icon-256.png" width="112" alt=""></p>

<h1 align="center">Loquara for iOS and Android</h1>

<p align="center">Speak anywhere, get text. Private dictation that runs entirely on your own phone.</p>

<p align="center">
  <a href="https://loquara.app">loquara.app</a> ·
  <a href="https://github.com/NikodemNowak/loquara">Windows, macOS and Linux</a> ·
  <a href="LICENSE">Apache-2.0</a>
</p>

<p align="center"><img src="https://raw.githubusercontent.com/NikodemNowak/loquara/main/docs/loquara.jpg" alt="Loquara on phones, laptops and a monitor, joined by the light of a voice"></p>

Speech is recognized on the device and is never sent anywhere: no account, no ads, no analytics. The internet is used only to download a language, 30–40 MB each. About 75 are available.

**Coming soon.** The apps work and the code is all here; the first release is being finished.

- **Android**: a keyboard that listens, the app with your notes, and a Quick Settings tile.
- **iOS**: a keyboard that listens, the app with your notes, the Action Button, Control Center and Live Activities. Loquara is not in the App Store; build it yourself or sideload the unsigned IPA.

## Android test

The Android app is open for testing on Google Play. Use the same Google account for both steps:

1. Join the [testers group](https://groups.google.com/g/loquara-testers).
2. [Become a tester](https://play.google.com/apps/testing/io.loquara.mobile) and install Loquara from Google Play.

Please stay in the test for 14 days: Google requires it before the app can be released to everyone. If something does not work, [open an issue](https://github.com/NikodemNowak/loquara-mobile/issues).

## What is where

- `crates/loquara-core`: the recognition core in Rust, shared by the phones and the desktop app: live recognition, quiet speech, vocabulary, and downloads checked against their SHA-256.
- `android`: Kotlin and Jetpack Compose.
- `ios`: SwiftUI, a project made by XcodeGen from `project.yml`.
- `i18n`: the texts of the interface.

## How fast it is

Loquara uses its own faster build of the TinyASR engine. `node bench/run.mjs` [compares it with the original](bench/README.md) on your computer.

## Build

The **Build iOS Unsigned IPA (Sideloadly)** and **Build Android APK** workflows build both apps on GitHub, also in a fork; no Mac is needed.

## License

[Apache License 2.0](LICENSE). The Loquara name and logo are not covered by it.

Speech is recognized by [TinyASR](https://github.com/dkaraush/tinyasr) and the [TinyASR models](https://huggingface.co/TelegramMessenger/TinyASR) by Telegram (Apache-2.0), downloaded by the app and not part of this repository.
