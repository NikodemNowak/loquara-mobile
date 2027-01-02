#!/usr/bin/env bash
# What to measure now.
source tools/arm.sh
kernels="sdot"
[ "$(uname)" = Linux ] && kernels="i8mm sdot neon"
for k in $kernels; do echo "=== tests $k"; TINYASR_KERNEL=$k cargo test --release --locked -p tinyasr --lib 2>&1 | grep -vE "\.\.\. ok$|Compiling|Download|^$"; done
all="base:f9ebe58 r9:3b198f1 line:24b66d3 u:d8d3782 new:HEAD~1"
ab=()
for b in $all; do
    build "${b#*:}" "${b%:*}" prof
    build "${b#*:}" "${b%:*}"
    ab+=("${b%:*}=$T/${b%:*}")
done
speech pl_pl
"$T/new-prof" download "$MODELS" pl-cs-sk
for k in $kernels; do [ $k = neon ] && continue; for i in 1 2 3; do for b in $all; do b=${b%:*}; echo "=== products $k $b"; TINYASR_KERNEL=$k "$T/$b-prof" products 9; done; done; done
for i in 1 2; do for b in base new; do echo "=== profile $b pl live"; "$T/$b-prof" profile "$MODELS" "$FLEURS" 1 live pl 6; done; done
echo "=== ab"
pairs=5; [ "$(uname)" = Linux ] || pairs=20
node tools/arm_ab.mjs "$MODELS" "$FLEURS" $pairs 6 pl live 1 "${ab[@]}"
