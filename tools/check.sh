#!/usr/bin/env bash
# The checks of a pull request. CI runs these same parts.
#
#   tools/check.sh                 all that this computer can run
#   tools/check.sh core android    only these parts
#   tools/check.sh memory races    the slow ones, which CI runs at night
set -euo pipefail
cd "$(dirname "$0")/.."

# Miri and the sanitizers need a nightly compiler. A fixed one, so that it breaks only when somebody changes it.
NIGHTLY=nightly-2026-12-30
skipped=()

# Whether a tool is there. On a computer its check is left out without it, in CI it has to be there.
has() {
    if command -v "$1" > /dev/null; then return; fi
    if [ -n "${CI:-}" ]; then
        echo "$1 is missing"
        exit 1
    fi
    skipped+=("$1: $2")
    return 1
}

core() {
    cargo fmt --check
    cargo clippy --all-targets --locked -- -D warnings
    cargo test --locked
}

# Recognizes real speech, for which it downloads a language pack.
speech() {
    cargo test --release --locked --test real_model -- --ignored
}

dependencies() {
    if has cargo-deny "cargo install --locked cargo-deny"; then cargo deny --locked check; fi
    if has cargo-machete "cargo install --locked cargo-machete"; then cargo machete; fi
    # Of the Android app; cargo-deny knows those of the core.
    if has osv-scanner "https://google.github.io/osv-scanner/installation"; then
        (cd android && ./gradlew -q :app:dependencies --configuration releaseRuntimeClasspath --write-locks > /dev/null)
        osv-scanner scan source --lockfile android/app/gradle.lockfile
    fi
}

workflows() {
    # Without advice on style.
    if has actionlint "https://github.com/rhysd/actionlint"; then
        SHELLCHECK_OPTS=--severity=warning actionlint
    fi
    if has zizmor "cargo install --locked zizmor"; then zizmor --offline --min-severity medium .github; fi
    if has shellcheck "https://www.shellcheck.net"; then shellcheck --severity=warning tools/*.sh; fi
}

translations() {
    python3 tools/i18n.py --check
}

android() {
    (cd android && ./gradlew ktlintCheck lintDebug testDebugUnitTest)
}

ios() {
    if ! has xcodegen "brew install xcodegen, on a Mac with Xcode"; then return; fi
    # Without the tests that only take pictures.
    xcrun swift-format lint --strict --recursive \
        ios/{Activity,Core,Look,Loquara,LoquaraKeyboard,LoquaraKeyboardTests,LoquaraTests,LoquaraWidget,Shared,Speech}
    ios_tests
}

# Runs the unit tests in a simulator. Takes more arguments for xcodebuild.
ios_tests() {
    # In CI an action has done this already.
    if [ -z "${CI:-}" ]; then
        tools/ios_core.sh
        (cd ios && xcodegen generate -q)
    fi
    local iphone
    iphone=$(xcrun simctl list devices available | awk '/iPhone/ && match($0, /[0-9A-F-]{36}/) && !id { id = substr($0, RSTART, 36) } END { print id }')
    # First without a simulator, which takes most of the processor while it starts.
    xcodebuild build-for-testing -quiet -project ios/Loquara.xcodeproj -scheme Loquara \
        -destination "generic/platform=iOS Simulator" -derivedDataPath ios/build \
        ARCHS=arm64 SWIFT_TREAT_WARNINGS_AS_ERRORS=YES COMPILER_INDEX_STORE_ENABLE=NO CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- "$@"
    xcrun simctl bootstatus "$iphone" -b
    TEST_RUNNER_LOQUARA_MODELS="${LOQUARA_MODELS:-}" \
        xcodebuild test-without-building -project ios/Loquara.xcodeproj -scheme Loquara \
        -destination "id=$iphone" -derivedDataPath ios/build \
        -test-timeouts-enabled YES -maximum-test-execution-time-allowance 180 \
        -skip-testing:LoquaraKeyboardTests/KeyboardLook "$@"
    # Otherwise CI waits long for its processes.
    xcrun simctl shutdown "$iphone"
}

# With watching, everything takes more memory than MemoryTests allows.
ios_races() {
    ios_tests -enableThreadSanitizer YES -skip-testing:LoquaraKeyboardTests/MemoryTests
}

ios_addresses() {
    ios_tests -enableAddressSanitizer YES -skip-testing:LoquaraKeyboardTests/MemoryTests
}

# The unsafe code of the core under an interpreter that knows every rule.
memory() {
    # The other tests are sound and numbers, without unsafe code, and take very long there.
    MIRIFLAGS=-Zmiri-disable-isolation \
        cargo "+$NIGHTLY" miri test --locked -p loquara-core --lib -- ffi stream recognizer
}

# Real speech with the memory (address) or the threads (thread) watched, also inside TinyASR.
# One test asks how soon the text comes, and here everything is slow.
sanitize() {
    # With names in the reports
    CARGO_PROFILE_RELEASE_STRIP=none CARGO_PROFILE_RELEASE_DEBUG=line-tables-only \
        RUSTFLAGS="-Zsanitizer=$1" RUSTDOCFLAGS="-Zsanitizer=$1" CARGO_TARGET_DIR="target/$1" \
        cargo "+$NIGHTLY" test --locked -Zbuild-std --target x86_64-unknown-linux-gnu --release -p loquara-core \
        --lib --test real_model -- --include-ignored --skip shows_text_before_it_is_final
}

races() {
    sanitize thread
}

addresses() {
    sanitize address
}

if [ $# = 0 ]; then set -- core dependencies workflows translations android ios; fi
for part in "$@"; do
    echo "== $part"
    "$part"
done
if [ ${#skipped[@]} -gt 0 ]; then
    echo "Left out, because these are missing:"
    printf '  %s\n' "${skipped[@]}"
fi
