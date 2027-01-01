#!/bin/bash
# Runs FirstStartTest on the connected emulator, every test with empty data, and collects its pictures and logs in
# android/e2e. Slows down the internet of this machine, so only for machines of a CI.
cd "$(dirname "$0")/../android" || exit 1
app=io.loquara.mobile
mkdir -p e2e
# The launcher of a slow emulator sometimes does not respond, and a dialog about it covers the app.
adb shell settings put global hide_error_dialogs 1
adb install -r app/build/outputs/apk/debug/app-debug.apk
adb install -r app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk

# Half a megabyte a second.
limit=(INPUT -p tcp --sport 443 -m hashlimit --hashlimit-name first --hashlimit-above 500kb/s
  --hashlimit-burst 500kb -j DROP)
network() {
  sudo iptables -D "${limit[@]}" 2> /dev/null
  [ "$1" = slow ] && sudo iptables -I "${limit[@]}"
  adb shell setprop debug.loquara.network.is "$1"
}

# What the tests ask for.
( while sleep 0.5; do
  asked=$(adb shell getprop debug.loquara.network | tr -d '\r')
  if [ -n "$asked" ] && [ "$asked" != "$(adb shell getprop debug.loquara.network.is | tr -d '\r')" ]; then
    network "$asked"
  fi
done ) &
server=$!
trap 'kill $server; network on' EXIT

failed=0
run() {
  local test=$1 look=$2
  echo "== $test ($look)"
  adb logcat -c
  adb shell am instrument -w -e look "$look" -e class "$app.FirstStartTest#$test" \
    "$app.test/androidx.test.runner.AndroidJUnitRunner" | tee "e2e/$look-$test.txt"
  grep -q "^OK (" "e2e/$look-$test.txt" || failed=1
  adb logcat -d > "e2e/$look-$test.log"
  grep -h "FIRST:" "e2e/$look-$test.log"
  adb pull "/sdcard/Android/data/$app/files/pictures" e2e/ > /dev/null
}
fresh() {
  adb shell cmd connectivity airplane-mode disable
  adb shell rm -f /data/local/tmp/filler
  adb shell ime disable $app/.ime.LoquaraImeService
  adb shell pm clear $app
}

fresh; run from_the_first_screen_to_the_first_words en
run is_not_shown_again_until_asked_for en
fresh; run closed_in_the_middle_of_a_download en
run goes_on_after_it_was_closed en
fresh; run loses_the_internet_and_goes_on_by_itself en
fresh; run refuses_the_microphone en
fresh; run skips_the_languages en
fresh; run turns_the_keyboard_on en
fresh; run has_a_full_disk en

adb shell cmd uimode night yes
fresh; adb shell cmd locale set-app-locales $app --locales pl
run from_the_first_screen_to_the_first_words pl
adb shell cmd uimode night no
adb shell settings put system font_scale 2.0
fresh; adb shell cmd locale set-app-locales $app --locales pl
run from_the_first_screen_to_the_first_words large
exit $failed
