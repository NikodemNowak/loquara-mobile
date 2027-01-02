#!/usr/bin/env bash
# What to measure now.
source tools/arm.sh
kernels="sdot"
[ "$(uname)" = Linux ] && kernels="i8mm sdot neon"
for k in $kernels; do echo "=== tests $k"; TINYASR_KERNEL=$k cargo test --release --locked -p tinyasr --lib 2>&1 | grep -vE "\.\.\. ok$|Compiling|Download|^$"; done
build f9ebe58 base prof
build HEAD new prof
build f9ebe58 base
build 3b198f1 r9
build be18e5a r13
build HEAD new
speech pl_pl
"$T/new-prof" download "$MODELS" pl-cs-sk
for k in $kernels; do for i in 1 2; do for b in base new; do echo "=== products $k $b"; TINYASR_KERNEL=$k "$T/$b-prof" products 9; done; done; done
for i in 1 2; do for b in base new; do echo "=== profile $b pl live"; "$T/$b-prof" profile "$MODELS" "$FLEURS" 1 live pl 6; done; done
echo "=== ab"
node tools/arm_ab.mjs "$MODELS" "$FLEURS" 10 6 pl live 1 base="$T/base" r9="$T/r9" r13="$T/r13" new="$T/new"
if [ "$(uname)" = Linux ]; then
    for k in sdot neon; do echo "=== ab $k"; node tools/arm_ab.mjs "$MODELS" "$FLEURS" 5 4 pl live 1 base="$T/base:TINYASR_KERNEL=$k" r9="$T/r9:TINYASR_KERNEL=$k" new="$T/new:TINYASR_KERNEL=$k"; done
fi
