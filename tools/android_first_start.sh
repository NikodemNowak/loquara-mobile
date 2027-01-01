#!/bin/bash
# Records the film for Google Play on the connected emulator.
cd "$(dirname "$0")/../android" || exit 1
mkdir -p e2e
app=io.loquara.mobile
adb shell settings put global hide_error_dialogs 1
adb install -g app/build/outputs/apk/debug/app-debug.apk
adb install app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk
# Fewer pixels, as the emulator draws without a graphics card.
adb shell wm size 540x1200
adb shell wm density 210
adb logcat -c
adb shell am instrument -w -e class $app.FilmTest $app.test/$app.StrictRunner | tee e2e/result.txt
adb logcat -d > e2e/logcat.txt
adb logcat -d -s Film > e2e/marks.txt
adb pull /sdcard/Android/data/$app/files/pictures e2e/
adb pull /sdcard/film.mp4 e2e/
grep -q "^OK (" e2e/result.txt
