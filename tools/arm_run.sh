#!/usr/bin/env bash
# What to measure now.
source tools/arm.sh
build origin/main base-prof prof
speech pl_pl en_us
"$T/base-prof" download "$MODELS" pl-cs-sk en-es-it-pt
if [ "$(uname)" = Linux ]; then lscpu; kernels="i8mm sdot neon"; else sysctl machdep.cpu hw.perflevel0 hw.l1dcachesize hw.l2cachesize; kernels=sdot; fi
for k in $kernels; do
    export TINYASR_KERNEL=$k
    echo "=== products $k"
    "$T/base-prof" products 20
    for l in pl en; do for m in live whole; do
        echo "=== profile $k $l $m"
        "$T/base-prof" profile "$MODELS" "$FLEURS" 1 $m $l 6
    done; done
done
echo "=== profile $k pl live, 4 threads"
"$T/base-prof" profile "$MODELS" "$FLEURS" 4 live pl 6 | head -40
