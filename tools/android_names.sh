#!/usr/bin/env bash
# Fails when shrinking renamed or removed what loquara_jni.c looks up by name: the app would crash at the first download.
# android_names.sh <release .apk or .aab>
set -euo pipefail

sdk="${ANDROID_HOME:?}"
dexdump=$(find "$sdk/build-tools" -name 'dexdump' -o -name 'dexdump.exe' | sort -V | tail -1)
folder=$(mktemp -d)
trap 'rm -rf "$folder"' EXIT
unzip -q -o "$1" -d "$folder"

found=$(find "$folder" -name '*.dex' -exec "$dexdump" {} \; | awk '
  /Class descriptor/ { inside = /Lio\/loquara\/mobile\/speech\/DownloadProgress;/ }
  inside && /name .*onProgress/ { print "yes" }')
if [ "$found" != yes ]; then
  echo "DownloadProgress.onProgress is missing in $1. See android/app/proguard-rules.pro."
  exit 1
fi

native=$(find "$folder" -name '*.dex' -exec "$dexdump" {} \; | awk '
  /Class descriptor/ { inside = /Lio\/loquara\/mobile\/speech\/LoquaraCore;/ }
  inside && /name .*nativeForeignLanguage/ { print "yes" }')
if [ "$native" != yes ]; then
  echo "LoquaraCore.nativeForeignLanguage is missing in $1. See android/app/proguard-rules.pro."
  exit 1
fi
