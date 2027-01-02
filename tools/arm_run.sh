#!/usr/bin/env bash
# What to measure now.
source tools/arm.sh
kernels="sdot"
[ "$(uname)" = Linux ] && kernels="i8mm"
build f9ebe58 base prof
build HEAD new prof
for k in $kernels; do for i in 1 2 3; do for b in base new:0 new:1 new:2 new:3; do echo "=== products $k $b"; KNOB=${b#*:} TINYASR_KERNEL=$k "$T/${b%:*}-prof" products 9; done; done; done
