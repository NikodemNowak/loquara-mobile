set -e
base=https://raw.githubusercontent.com/dkaraush/tinyasr/82df8aaa266baacd80f54f80459028dd24e55b31/models
mkdir -p target/p
for f in pl-cs-sk.tzf en-es-it-pt.tzf fr-de.tzf silero_vad.onnx; do [ -f target/p/$f ] || curl -fsSL $base/$f.gz | gunzip > target/p/$f; done
cargo build --release -q -p tinyasr --example compare
x=target/release/examples/compare
for l in en pl de; do case $l in en) m=en-es-it-pt;; pl) m=pl-cs-sk;; de) m=fr-de;; esac
for t in 1 2 4; do for r in 1 2 3; do
for v in now longer; do
if [ $v = longer ]; then export LONGER=1; else unset LONGER; fi
echo "$l $t $v $($x live target/p/$m.tzf target/p/silero_vad.onnx crates/loquara-core/tests/audio/$l.wav $l $t 5 | tail -n +2 | sort -n | head -1)"
done; done; done; done
