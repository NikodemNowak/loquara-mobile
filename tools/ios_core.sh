#!/usr/bin/env bash
# Builds the Rust core for iPhones and their simulator, as the framework that the Xcode project uses.
set -euo pipefail
cd "$(dirname "$0")/.."
# The C code of the core otherwise targets the newest iOS.
export IPHONEOS_DEPLOYMENT_TARGET=17.0
cargo build --release --locked --target aarch64-apple-ios --target aarch64-apple-ios-sim -p loquara-core
rm -rf ios/Frameworks/LoquaraCore.xcframework
mkdir -p ios/Frameworks
xcodebuild -create-xcframework \
    -library target/aarch64-apple-ios/release/libloquara_core.a \
    -headers crates/loquara-core/include \
    -library target/aarch64-apple-ios-sim/release/libloquara_core.a \
    -headers crates/loquara-core/include \
    -output ios/Frameworks/LoquaraCore.xcframework
