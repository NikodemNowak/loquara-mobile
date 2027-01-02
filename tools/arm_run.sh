#!/usr/bin/env bash
# What to measure now.
source tools/arm.sh
kernels="sdot"
[ "$(uname)" = Linux ] && kernels="i8mm sdot neon"
for k in $kernels; do echo "=== tests $k"; TINYASR_KERNEL=$k cargo test --release --locked -p tinyasr --lib 2>&1 | grep -vE "\.\.\. ok$|Compiling|Download|^$"; done
build f9ebe58 base prof
build HEAD new prof
for k in $kernels; do for i in 1 2 3; do for b in base new; do echo "=== products $k $b"; TINYASR_KERNEL=$k "$T/$b-prof" products 9; done; done; done
CARGO_PROFILE_RELEASE_LTO=off cargo rustc --quiet --release --locked -p tinyasr --lib --crate-type rlib -- --emit asm="$T/a.s" -Awarnings
echo "=== asm"
awk '/^_?_?ZN?.*:$|^"?_?_ZN.*:$|^_?_R.*:$/ { p = ($0 ~ /(4Conv|add_rows|convnext|AttnW|attn|swoosh|softmax|pack_)/) } p' "$T/a.s" | grep -vE '^\s*\.(cfi|loc|p2align|file)' | grep -vE "^\s*(;|//|#)"
