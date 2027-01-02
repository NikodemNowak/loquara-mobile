#!/usr/bin/env bash
# What to measure now.
source tools/arm.sh
kernels="sdot"
[ "$(uname)" = Linux ] && kernels="i8mm sdot neon"
for k in $kernels; do echo "=== tests $k"; TINYASR_KERNEL=$k cargo test --release --locked -p tinyasr --lib 2>&1 | grep -vE "^test .* ok$|Compiling|Download" ; done
build f9ebe58 base prof
build HEAD new prof
for k in $kernels; do for i in 1 2 3; do for b in base new; do echo "=== products $k $b"; TINYASR_KERNEL=$k "$T/$b-prof" products 15; done; done; done
