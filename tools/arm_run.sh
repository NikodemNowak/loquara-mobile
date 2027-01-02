#!/usr/bin/env bash
# What to measure now.
source tools/arm.sh
if [ "$(uname)" = Linux ]; then kernels="i8mm sdot neon"; else kernels=sdot; fi
for k in $kernels; do echo "=== tests $k"; TINYASR_KERNEL=$k cargo test --release --locked -p tinyasr --lib 2>&1 | grep -vE "\.\.\. ok$|Compiling|^$"; done
build origin/main base-prof prof
build HEAD new-prof prof
ls -l "$T"/*-prof
for k in $kernels; do for i in 1 2 3; do for b in base new; do
    echo "=== products $k $b"
    TINYASR_KERNEL=$k "$T/$b-prof" products 15
done; done; done
cargo rustc --quiet --release --locked -p tinyasr --lib --crate-type rlib -- --emit asm -Awarnings
echo "=== asm"
cat target/release/deps/tinyasr*.s | awk '/^_?_?ZN?.*:$|^_?_R.*:$/ { p = ($0 ~ /(4neon|swoosh|logistic|softmax|kernels4four|pack_)/) } p' | grep -vE '^\s*\.(cfi|loc|p2align|file)' | grep -vE "^\s*(;|//|#)"
