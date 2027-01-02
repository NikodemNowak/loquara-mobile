#!/usr/bin/env bash
# What to measure now.
source tools/arm.sh
kernel="sdot"
[ "$(uname)" = Linux ] && kernel="i8mm"
build f9ebe58 base
build HEAD new
build f9ebe58 base prof
build HEAD new prof
speech pl_pl
"$T/new" download "$MODELS" pl-cs-sk
for i in 1 2; do for b in base new; do echo "=== time $b"; "$T/$b" time "$MODELS" "$FLEURS" 1 live pl 6; done; done
for b in base new; do echo "=== profile $b pl live"; "$T/$b-prof" profile "$MODELS" "$FLEURS" 1 live pl 6; done
node "$T/arm_ab.mjs" "$MODELS" "$FLEURS" 7 8 pl live,whole 1,4 "base=$T/base" "new=$T/new"
