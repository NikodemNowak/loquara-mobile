#!/usr/bin/env bash
# What to measure now.
source tools/arm.sh
linux=; [ "$(uname)" = Linux ] && linux=1
kernels="sdot"; [ -n "$linux" ] && kernels="i8mm sdot neon scalar f32"
for k in $kernels; do echo "=== tests $k"; TINYASR_KERNEL=$k cargo test --release --locked -p tinyasr --lib 2>&1 | grep -E "test result|panicked|^m[0-9]|FAILED" -A2 || true; done
build f9ebe58 base
build HEAD new
if [ -n "$linux" ]; then
    for k in scalar f32; do echo "=== tests $k, base"; (cd "$T/src-base" && TINYASR_KERNEL=$k cargo test --release --locked -p tinyasr --lib --target-dir "$T/target-test" 2>&1 | grep -E "test result|panicked|FAILED" -A2 || true); done
fi
speech pl_pl en_us de_de ar_eg
"$T/new" download "$MODELS" pl-cs-sk en-es-it-pt fr-de ar
# texts <build> <kernel or auto> <threads>
texts() {
    local kernel=(); [ "$2" = auto ] || kernel=("TINYASR_KERNEL=$2")
    for l in "pl 100" "en 100" "de 100" "ar 50"; do env "${kernel[@]+"${kernel[@]}"}" "$T/$1" texts "$MODELS" "$FLEURS" "$3" $l 0; done > "$T/texts-$1-$2-$3"
}
texts base auto 1 & texts new auto 1 & wait
texts base auto 4 & texts new auto 4 & wait
if [ -n "$linux" ]; then texts new sdot 1 & texts new neon 1 & texts new sdot 4 & wait; fi
echo "=== texts"
want=$T/texts-base-auto-1
[ "$(wc -l < "$want")" -eq 700 ]
echo "reference: $(wc -l < "$want") texts, $(wc -w < "$want") words, $(cut -f3 "$want" | sort -u | wc -l) different"
for f in "$T"/texts-*; do
    if cmp -s "$f" "$want"; then echo "$(basename "$f"): $(wc -l < "$f") texts, the same file"; else echo "$(basename "$f"): $(wc -l < "$f") texts, DIFFERENT"; diff "$want" "$f" | head -8 || true; fi
done
echo "=== ab"
if [ -n "$linux" ]; then
    node tools/arm_ab.mjs "$MODELS" "$FLEURS" 7 8 pl,en live,whole 1,4 base="$T/base" new="$T/new"
    for k in sdot neon; do echo "=== ab $k"; node tools/arm_ab.mjs "$MODELS" "$FLEURS" 7 8 pl live,whole 1,4 base="$T/base:TINYASR_KERNEL=$k" new="$T/new:TINYASR_KERNEL=$k"; done
else
    sysctl hw.ncpu hw.physicalcpu
    build 3380b3f nofetch
    node tools/arm_ab.mjs "$MODELS" "$FLEURS" 20 8 pl live,whole 3,2 base="$T/base" new="$T/new" nofetch="$T/nofetch"
fi
