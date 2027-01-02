#!/usr/bin/env bash
# What to measure now.
source tools/arm.sh
build HEAD new
if [ "$(uname)" = Darwin ]; then sysctl hw | grep -i -E "amx|sme|perflevel|arm.FEAT" || true; "$T/new" sgemm; fi
