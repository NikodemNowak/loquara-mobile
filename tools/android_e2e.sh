#!/bin/sh
# Runs the end-to-end test on the connected emulator and collects its pictures and log in android/e2e.
cd "$(dirname "$0")/../android" || exit 1
mkdir -p e2e
app=io.loquara.mobile
# On a slow machine the launcher stops responding, and the system says so on top of our app.
adb shell settings put global hide_error_dialogs 1
adb install -g app/build/outputs/apk/debug/app-debug.apk
adb install app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk
# This also closes a message that was there before.
adb shell am force-stop com.google.android.apps.nexuslauncher
adb logcat -c
adb shell am instrument -w -e class $app.DictationEndToEndTest $app.test/androidx.test.runner.AndroidJUnitRunner | tee e2e/result.txt
adb logcat -d > e2e/logcat.txt
adb pull /sdcard/Android/data/$app/files/pictures e2e/
grep -q "^OK (" e2e/result.txt
