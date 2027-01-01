set -e
base=https://raw.githubusercontent.com/dkaraush/tinyasr/82df8aaa266baacd80f54f80459028dd24e55b31/models
mkdir -p target/p
for f in pl-cs-sk.tzf en-es-it-pt.tzf silero_vad.onnx; do [ -f target/p/$f ] || curl -fsSL $base/$f.gz | gunzip > target/p/$f; done
sysctl -n machdep.cpu.brand_string hw.ncpu 2>/dev/null || true
cargo build --release -q -p tinyasr --features prof --example stages
x=target/release/examples/stages
$x
for l in en pl; do m=en-es-it-pt; [ $l = pl ] && m=pl-cs-sk
for t in 1 2 4; do $x target/p/$m.tzf target/p/silero_vad.onnx crates/loquara-core/tests/audio/$l.wav $l $t; done; done
