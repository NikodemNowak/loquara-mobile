#!/usr/bin/env bash
# What to measure now.
source tools/arm.sh
cargo rustc --quiet --release --locked -p tinyasr --lib --crate-type rlib -- --emit asm="$T/a.s" -Awarnings
echo "=== asm"
awk '/^_?_?ZN?.*:$|^_?_R.*:$/ { p = ($0 ~ /(4neon|swoosh|logistic|softmax|kernels4four|pack_)/) } p' "$T/a.s" | { grep -vE '^\s*(\.(cfi|loc|p2align|file)|;|//|#)' || true; }
