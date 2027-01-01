# Contributing

Bug reports, translations and code are welcome. For a bigger change, open an issue first so we can
agree on the direction.

## Principles

- **Private.** Audio and text stay on the phone. The network is used only to download language packs.
- **Simple.** People choose languages, not models. Every screen should make sense without a manual.
- **Light.** Think twice before adding a dependency. Nothing runs when nobody is dictating.
- **Native.** Compose on Android, SwiftUI on iOS, shared recognition in Rust.

## Layout

| Folder | What is there |
| --- | --- |
| `crates/loquara-core` | Recognition, language detection and downloads, with a C interface |
| `android` | The Android app, voice keyboard and Quick Settings tile |
| `ios` | The iOS app, keyboard, widget and shortcuts |
| `i18n` | Interface texts of both apps |
| `tools` | Scripts |

## Setup

- **Core:** [Rust](https://rustup.rs) stable.
- **Android:** JDK 17, Android SDK 36, NDK 27 and `cargo install cargo-ndk`. Build the core with
  `cargo ndk -t arm64-v8a -o android/app/src/main/jniLibs build --release -p loquara-core`
  (`x86_64` and `-PloquaraAbis=x86_64` for an emulator), then open `android` in Android Studio.
- **iOS:** Xcode 16 and `brew install xcodegen`. Run `tools/ios_core.sh`, then `xcodegen` in `ios`.

## Before a pull request

```bash
tools/check.sh
```

It runs what this computer can and names the tools it misses; the same checks run for every pull
request. `tools/check.sh core android` runs only some of them. `cargo fmt`, `./gradlew ktlintFormat`
and `xcrun swift-format format --in-place` put the code in order. Add a test for what you change where one is possible,
and say on which phone you tried it.

Code should read well without comments. Use a comment to explain why, not what. Keep commit
messages short, in English and in the imperative: "Fix the tile on Android 14".

## Translations

Texts live in `i18n/<language>.json`; `en.json` is the source.

1. Edit a file, or copy `en.json` to a new one named with the language's
   [BCP 47 tag](https://en.wikipedia.org/wiki/IETF_language_tag), such as `nl` or `pt-BR`.
2. Keep placeholders such as `{language}` unchanged. Prefer short, plain sentences.
3. Run `python tools/i18n.py`, which checks the texts and writes the files both apps use.

Most translations have not been checked by native speakers yet. Corrections are very welcome.

## License

By contributing you agree that your work is published under the [Apache License 2.0](LICENSE).
