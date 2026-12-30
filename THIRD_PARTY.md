# Third-party work

Loquara stands on the work of others. Thank you.

| What | Used for | License |
| --- | --- | --- |
| [TinyASR](https://github.com/dkaraush/tinyasr) and [its models](https://huggingface.co/TelegramMessenger/TinyASR) by Telegram | Speech recognition, language detection, paragraphs | Apache-2.0 |
| [Silero VAD](https://github.com/snakers4/silero-vad) | Finding speech in a recording | MIT |
| [FLEURS](https://huggingface.co/datasets/google/fleurs) by Google | Test recordings, not part of the apps | CC BY 4.0 |
| [AndroidX and Jetpack Compose](https://developer.android.com/jetpack) | Android interface | Apache-2.0 |
| [Onest](https://github.com/googlefonts/onest) by The Onest Project Authors | Font on iOS, in three fixed weights ([license](ios/Shared/Fonts/Onest-OFL.txt)) | OFL-1.1 |
| [Omi](https://github.com/BasedHardware/omi) by Based Hardware Contributors | Moving the Live Activity on iOS (notice below) | MIT |
| [Material Symbols](https://fonts.google.com/icons) | Icons | Apache-2.0 |

`cargo tree -p loquara-core -e normal --format "{p} {l}"` lists every Rust library in the core with
its license.

## Omi

`ios/LoquaraWidget/ClockHand.swift` follows the Live Activity of [Omi](https://github.com/BasedHardware/omi).

> MIT License
>
> Copyright (c) 2024 Based Hardware Contributors
>
> Permission is hereby granted, free of charge, to any person obtaining a copy of this software and
> associated documentation files (the "Software"), to deal in the Software without restriction, including
> without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
> copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the
> following conditions:
>
> The above copyright notice and this permission notice shall be included in all copies or substantial
> portions of the Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT
> LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO
> EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN
> AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE
> OR OTHER DEALINGS IN THE SOFTWARE.
