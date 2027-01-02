#!/usr/bin/env bash
# What to measure now.
source tools/arm.sh
node tools/arm_lab.mjs > "$T/lab.rs"
rustc -O -Awarnings -o "$T/lab" "$T/lab.rs"
"$T/lab"
cargo rustc --quiet --release --locked -p tinyasr --lib --crate-type rlib -- --emit asm -Awarnings
echo "=== asm"
cat target/release/deps/tinyasr*.s | awk '/^_?_?ZN?.*:$|^_?_R.*:$/ { p = ($0 ~ /(4neon|swoosh|logistic|softmax|kernels4four)/) } p' | grep -vE '^\s*\.(cfi|loc|p2align|file)' 
