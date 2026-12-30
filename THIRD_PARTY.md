# Third-party work

Loquara stands on the work of others. Thank you.

| What | Used for | License |
| --- | --- | --- |
| [TinyASR](https://github.com/dkaraush/tinyasr) and [its models](https://huggingface.co/TelegramMessenger/TinyASR) by Telegram | Speech recognition, language detection, paragraphs | Apache-2.0 |
| [Silero VAD](https://github.com/snakers4/silero-vad) | Finding speech in a recording | MIT |
| [FLEURS](https://huggingface.co/datasets/google/fleurs) by Google | Test recordings, not part of the apps | CC BY 4.0 |
| [AndroidX and Jetpack Compose](https://developer.android.com/jetpack) | Android interface | Apache-2.0 |
| [Onest](https://github.com/googlefonts/onest) by The Onest Project Authors | Font on iOS, in three fixed weights ([license](ios/Shared/Fonts/Onest-OFL.txt)) | OFL-1.1 |
| [Material Symbols](https://fonts.google.com/icons) | Icons | Apache-2.0 |

`cargo tree -p loquara-core -e normal --format "{p} {l}"` lists every Rust library in the core with
its license.
