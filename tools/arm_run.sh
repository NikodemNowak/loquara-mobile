#!/usr/bin/env bash
# What to measure now.
source tools/arm.sh
node tools/arm_lab.mjs > "$T/lab.rs"
rustc -O -Awarnings -o "$T/lab" "$T/lab.rs"
"$T/lab" | grep -v "1 op"
