#!/usr/bin/env bash
# Builds and data for the measurements on ARM runners; sourced by tools/arm_run.sh.
set -euo pipefail
T=${RUNNER_TEMP:-/tmp}/arm
REPO=$PWD
MODELS=$T/models
FLEURS=$T/fleurs
mkdir -p "$T" "$FLEURS"
cp crates/loquara-core/examples/arm.rs "$T/arm.rs"
cp tools/arm_count.mjs tools/arm_ab.mjs "$T/"

# build <commit> <name> [prof]: $T/<name>
build() {
    local src=$T/src-$2${3:+-$3}
    git worktree add --quiet --force --detach "$src" "$1"
    mkdir -p "$src/crates/loquara-core/examples"
    cp "$T/arm.rs" "$src/crates/loquara-core/examples/arm.rs"
    local flags="-Awarnings" features=()
    if [ "${3:-}" = prof ]; then
        node "$T/arm_count.mjs" "$src"
        flags="$flags --cfg prof"
        features=(--features tinyasr/prof)
    fi
    (cd "$src" && RUSTFLAGS="$flags" cargo build --quiet --release --locked -p loquara-core --example arm ${features[@]+"${features[@]}"} --target-dir "$T/target-${3:-plain}")
    cp "$T/target-${3:-plain}/release/examples/arm" "$T/$2${3:+-$3}"
}

# speech <fleurs folder>..
speech() {
    for l in "$@"; do
        mkdir -p "$FLEURS/$l"
        curl -fsSL --retry 3 -o "$FLEURS/$l/test.tsv" "https://huggingface.co/datasets/google/fleurs/resolve/main/data/$l/test.tsv"
        curl -fsSL --retry 3 "https://huggingface.co/datasets/google/fleurs/resolve/main/data/$l/audio/test.tar.gz" | tar -xzf - -C "$FLEURS/$l"
    done
}
