#!/usr/bin/env bash
# What to measure now.
source tools/arm.sh
if [ "$(uname)" = Linux ]; then kernels="i8mm sdot neon"; else kernels=sdot; fi
for k in $kernels; do echo "=== tests $k"; TINYASR_KERNEL=$k cargo test --release --locked -p tinyasr 2>&1 | grep -vE "\.\.\. ok$|Compiling|^$"; done
build origin/main base-prof prof
build HEAD new-prof prof
for k in $kernels; do for i in 1 2; do for b in base new; do
    echo "=== products $k $b"
    TINYASR_KERNEL=$k "$T/$b-prof" products 15
done; done; done
