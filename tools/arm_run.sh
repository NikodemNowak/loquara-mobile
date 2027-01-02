#!/usr/bin/env bash
# What to measure now.
source tools/arm.sh
linux=; [ "$(uname)" = Linux ] && linux=1
rustup component add clippy >/dev/null 2>&1 || true
cargo clippy -p tinyasr --all-targets --locked -- -D warnings 2>&1 | tail -30
rustup target add armv7-linux-androideabi wasm32-unknown-unknown >/dev/null 2>&1
cargo check -q -p tinyasr --lib --locked --target armv7-linux-androideabi
RUSTFLAGS="-Ctarget-feature=+simd128" cargo check -q -p tinyasr --lib --locked --target wasm32-unknown-unknown
kernels="sdot"; [ -n "$linux" ] && kernels="i8mm sdot neon scalar f32"
for k in $kernels; do echo "=== tests $k"; TINYASR_KERNEL=$k cargo test --release --locked -p tinyasr --lib 2>&1 | grep "test result"; done
build f9ebe58 base
build HEAD new
speech pl_pl en_us de_de ar_eg
"$T/new" download "$MODELS" pl-cs-sk en-es-it-pt fr-de ar
# texts <build> <kernel or -> <threads>: in the background, one processor each
texts() {
    local kernel=(); [ "$2" = - ] || kernel=("TINYASR_KERNEL=$2")
    for l in "pl 100" "en 100" "de 100" "ar 50"; do env "${kernel[@]+"${kernel[@]}"}" "$T/$1" texts "$MODELS" "$FLEURS" "$3" $l 0; done > "$T/texts-$1-$2-$3"
}
texts base - 1 & texts new - 1 & wait
texts base - 4 & texts new - 4 & wait
if [ -n "$linux" ]; then texts new sdot 1 & texts new neon 1 & texts new sdot 4 & wait; fi
echo "=== texts"
for f in "$T"/texts-*; do echo "$(basename "$f"): $(wc -l < "$f") texts, $(cmp -s "$f" "$T/texts-base--1" && echo same || echo "$(diff "$f" "$T/texts-base--1" | grep -c '^<') differ")"; done
echo "=== ab"
pairs=7; [ -n "$linux" ] || pairs=14
node tools/arm_ab.mjs "$MODELS" "$FLEURS" $pairs 8 pl,en live,whole 1,4 base="$T/base" new="$T/new"
if [ -n "$linux" ]; then
    for k in sdot neon; do echo "=== ab $k"; node tools/arm_ab.mjs "$MODELS" "$FLEURS" 7 8 pl live,whole 1,4 base="$T/base:TINYASR_KERNEL=$k" new="$T/new:TINYASR_KERNEL=$k"; done
fi
