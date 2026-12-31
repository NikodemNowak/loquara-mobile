#!/bin/bash
# Hours of speech in the app on the connected emulator, which needs a system image without Google Play.
# Prints a line with memory and processor time for every few minutes and keeps it in android/long.
#
#   tools/android_long.sh hours 130   records so many minutes, as fast as the emulator goes
#   tools/android_long.sh killed 60   ends the process after so many minutes and opens the app again
#   tools/android_long.sh limit 360   waits until the recording ends by itself
#   tools/android_long.sh real 125    at the pace of a real microphone, in the background, with the screen locked
#   tools/android_long.sh full 5      with a disk that has no room for apps after so many minutes
#   tools/android_long.sh call 3      with a phone call in between
set -u
mode=$1
minutes=$2
case $mode in hours | killed | limit | real | full | call) ;; *) exit 2 ;; esac
[[ $minutes =~ ^[0-9]+$ ]] || exit 2
app=io.loquara.mobile
data=/data/data/$app
service=$app/.dictation.DictationService
cd "$(dirname "$0")/../android" || exit 1
mkdir -p long
log=long/$mode.csv
speed=20
[ "$mode" = real ] || [ "$mode" = call ] && speed=0
# So that the text is ready soon after the sound and is saved while the disk is full
[ "$mode" = full ] && speed=2

fail() {
  echo "FAILED: $*" | tee -a "$log"
  finish_log
  exit 1
}
finish_log() {
  adb logcat -d > "long/$mode-logcat.txt"
  adb exec-out screencap -p > "long/$mode-end.png"
  adb shell dumpsys activity services $app > "long/$mode-services.txt"
  adb shell dumpsys batterystats $app > "long/$mode-battery.txt"
}
on_phone() { adb shell "$1" 2> /dev/null | tr -d '\r'; }
pid() { on_phone "pidof $app"; }
bytes() { on_phone "stat -c %s $data/files/recordings/*.pcm" | head -1; }
# Milliseconds and characters of the newest note
note() { on_phone "sqlite3 $data/databases/notes.db 'select duration_ms, length(text) from notes order by id desc limit 1'"; }
words() { on_phone "sqlite3 $data/databases/notes.db 'select text from notes order by id desc limit 1'"; }
tell() { adb shell am start-foreground-service -n $service -a "$app.$1" > /dev/null; }

sample() {
  local pid size text memory time
  pid=$(pid)
  [ -n "$pid" ] || return 1
  size=$(bytes)
  text=$(on_phone "cat $data/files/recordings/*.journal" | grep -ao '"end":[0-9]*' | tail -1 | grep -o '[0-9]*$')
  memory=$(on_phone "dumpsys meminfo $pid" | awk '/TOTAL PSS:/ { print $3 }')
  time=$(on_phone "cat /proc/$pid/stat" | sed 's/.*) //' | awk '{ print ($12 + $13) / 100 }')
  awk -v wall="$(($(date +%s) - began))" -v size="${size:-0}" -v text="${text:-0}" -v memory="${memory:-0}" \
    -v time="$time" 'BEGIN { printf "%d, %.1f, %.1f, %.1f, %.1f\n", wall, size / 1920000, text / 960000, memory / 1024, time }' \
    | tee -a "$log"
}
recorded() { awk -v size="$(bytes)" 'BEGIN { print int(size / 1920000) }'; }

wait_for_note() {
  local before=$1 i
  for i in $(seq 1 "$2"); do
    [ "$(note)" != "$before" ] && return 0
    [ $((i % 6)) = 0 ] && sample
    sleep 5
  done
  return 1
}

check_note() {
  local found duration characters rounds count
  found=$(note)
  duration=${found%%|*}
  characters=${found##*|}
  words > "long/$mode-text.txt"
  # Each is said once in 9.42 seconds.
  rounds=$((duration / 9420))
  echo "note: $((duration / 60000)) minutes, $characters characters, $(wc -w < "long/$mode-text.txt") words" | tee -a "$log"
  for word in podróży hotelu; do
    count=$(grep -o "$word" "long/$mode-text.txt" | wc -l)
    echo "note: $word $count times in $rounds rounds" | tee -a "$log"
    [ "$count" -ge $((rounds * 90 / 100)) ] || fail "text is missing"
  done
  [ "$((duration / 60000))" -ge "$1" ] || fail "sound is missing"
  [ -z "$(on_phone "ls $data/files/recordings")" ] || fail "a recording was left behind"
}

: > "$log"
adb root > /dev/null
sleep 3
adb wait-for-device
adb install -r -g app/build/outputs/apk/debug/app-debug.apk > /dev/null
adb install -r app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk > /dev/null
adb shell am instrument -w -e speed $speed -e class $app.LongRecordingSetup \
  $app.test/androidx.test.runner.AndroidJUnitRunner | tee long/$mode-setup.txt
grep -q "^OK (1" long/$mode-setup.txt || fail "the app is not ready"
adb logcat -G 16M
adb logcat -c
adb shell wm dismiss-keyguard
adb shell am start -W -n $app/.MainActivity > /dev/null
sleep 5
began=$(date +%s)
echo "seconds, minutes recorded, minutes of finished text, memory in MB, processor in s" | tee -a "$log"
tell START
sleep 5
[ -n "$(bytes)" ] || fail "nothing is recorded"

case $mode in
  hours)
    while [ "$(recorded)" -lt "$minutes" ]; do
      sample || fail "the app is gone"
      sleep 10
    done
    adb exec-out screencap -p > long/$mode-recording.png
    ended=$(date +%s)
    tell FINISH
    wait_for_note "" 720 || fail "no note"
    echo "note: ready $(($(date +%s) - ended)) s after the end" | tee -a "$log"
    sleep 3
    ;;
  full)
    while [ "$(recorded)" -lt "$minutes" ]; do sleep 2; done
    before=$(pid)
    # Not as root, who would take the last bytes from the system too and bring it down.
    adb shell su shell dd if=/dev/zero of=/data/local/tmp/fill bs=1M > /dev/null 2>&1
    adb shell su shell dd if=/dev/zero of=/data/local/tmp/fill2 bs=4k > /dev/null 2>&1
    echo "full: $(on_phone "df -k /data" | tail -1), $(bytes) bytes of sound" | tee -a "$log"
    # The system of the emulator does not live much longer with such a disk.
    sleep 12
    adb exec-out screencap -p > long/$mode-ended.png
    adb logcat -d | grep -E "Loquara *:" | grep -v "^	" | tail -20 | tee -a "$log"
    after=$(pid)
    echo "full: $(note), recordings: $(on_phone "ls $data/files/recordings" | tr '\n' ' ')" | tee -a "$log"
    adb shell rm /data/local/tmp/fill /data/local/tmp/fill2
    [ "$after" = "$before" ] || fail "the app was closed"
    adb shell input keyevent HOME
    sleep 65
    adb shell am start -n $app/.MainActivity > /dev/null
    wait_for_note "" 120 || fail "no note"
    sleep 3
    ;;
  limit)
    # Ends by itself after six hours.
    wait_for_note "" 2160 || fail "no note"
    sleep 3
    ;;
  killed)
    while [ "$(recorded)" -lt "$minutes" ]; do
      sample || fail "the app is gone"
      sleep 10
    done
    # Like a crash or an empty battery: the app hears nothing of it.
    adb shell kill -9 "$(pid)"
    sample
    echo "killed with $(bytes) bytes" | tee -a "$log"
    sleep 5
    adb shell am start -W -n $app/.MainActivity > /dev/null
    sleep 4
    adb exec-out screencap -p > long/$mode-opened.png
    wait_for_note "" 720 || fail "no note"
    sleep 3
    ;;
  real)
    adb shell locksettings set-pin 1234
    adb shell dumpsys battery unplug
    adb shell input keyevent HOME
    adb shell input keyevent SLEEP
    while [ $(($(date +%s) - began)) -lt $((minutes * 60)) ]; do
      sleep 55
      sample || fail "the app is gone"
      # After a quarter of an hour the phone lies still in the deepest sleep it knows.
      [ $(($(date +%s) - began)) -gt 900 ] && adb shell dumpsys deviceidle force-idle > /dev/null
    done
    {
      echo "after $(($(date +%s) - began)) s: $(on_phone "dumpsys deviceidle get deep"), $(on_phone "dumpsys power" | grep -m1 mWakefulness=)"
      on_phone "dumpsys power" | grep -iE "PARTIAL_WAKE_LOCK"
      on_phone "dumpsys activity services $app" | grep -E "isForeground|startForegroundCount"
      on_phone "dumpsys audio" | grep -iE "$app|silenced" | tail -5
    } | tee -a "$log"
    ended=$(date +%s)
    tell FINISH
    wait_for_note "" 360 || fail "no note"
    echo "note: ready $(($(date +%s) - ended)) s after the end, still locked" | tee -a "$log"
    adb shell input keyevent WAKEUP
    ;;
  call)
    sleep 40
    adb shell input keyevent HOME
    adb emu gsm call 5551234
    sleep 5
    adb shell input keyevent CALL
    for i in 1 2 3 4; do sleep 5; sample; done
    on_phone "dumpsys audio" | grep -iE "mode|silenced|$app" | tail -20 | tee -a "$log"
    adb shell cmd statusbar expand-notifications
    sleep 2
    adb exec-out screencap -p > long/$mode-during.png
    adb shell cmd statusbar collapse
    adb emu gsm cancel 5551234
    for i in $(seq $((minutes * 6))); do sleep 10; [ $((i % 3)) = 0 ] && sample; done
    tell FINISH
    wait_for_note "" 60 || fail "no note"
    ;;
esac
finish_log
check_note $((minutes - 1))
