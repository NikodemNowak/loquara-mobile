#!/bin/bash
# Runs FirstStartTests on the simulator $UDID, and does for them what a test cannot. Changes the firewall and the
# microphone of this machine, so only for machines of a CI. Pictures and logs land in first-start/.
out=$PWD/first-start
folder=$(mktemp -d)
app=io.loquara.mobile
bundle=$PWD/ios/build/Build/Products/Debug-iphonesimulator/Loquara.app
audio=$PWD/crates/loquara-core/tests/audio
interface=$(route -n get default | awk '/interface:/ { print $2 }')
simctl() { xcrun simctl "$@"; }
mkdir -p "$out"
cp i18n/en.json i18n/pl.json "$folder"

packs() { echo "$(simctl get_app_container "$UDID" $app group.io.loquara.mobile)/packs"; }

network() {
  case $1 in
    # 1 MB a second.
    slow)
      sudo dnctl pipe 1 config bw 8Mbit/s
      echo "dummynet in quick proto tcp from any port 443 to any pipe 1" | sudo pfctl -q -f -
      ;;
    off) printf 'block return quick proto tcp from any to any port 443\nblock drop quick proto tcp from any port 443 to any\n' | sudo pfctl -q -f - ;;
    on) echo "pass all" | sudo pfctl -q -f - ;;
    down) sudo ifconfig "$interface" down ;;
    up) sudo ifconfig "$interface" up ;;
  esac
}

disk() {
  if [ "$1" = full ]; then
    # The languages lie on a small disk of their own.
    hdiutil create -size 500m -fs HFS+ -volname FirstStart -ov "$folder/disk.dmg"
    hdiutil attach "$folder/disk.dmg" -mountpoint "$folder/disk" -nobrowse
    mkdir "$folder/disk/packs"
    mkfile $(($(df -m "$folder/disk" | awk 'NR == 2 { print $4 }') - 12))m "$folder/disk/filler"
    df -m "$folder/disk"
    rm -rf "$(packs)"
    ln -s "$folder/disk/packs" "$(packs)"
  else
    rm "$folder/disk/filler"
  fi
}

serve() {
  while true; do
    if [ -f "$folder/ask" ]; then
      read -r what value < <(cat "$folder/ask"; echo)
      rm "$folder/ask"
      echo "$(date +%T) $what $value" >&2
      reply=""
      case $what in
        fresh)
          simctl terminate "$UDID" $app
          simctl uninstall "$UDID" $app
          simctl privacy "$UDID" reset all $app
          simctl install "$UDID" "$bundle"
          ;;
        allow) simctl privacy "$UDID" grant microphone $app ;;
        # As the switches in Settings, which the simulator shows only now and then.
        keyboard)
          simctl spawn "$UDID" defaults write -g AppleKeyboards -array "en_US@sw=QWERTY;hw=Automatic" $app.keyboard emoji@sw=Emoji
          simctl spawn "$UDID" defaults read -g AppleKeyboards
          sqlite3 "$HOME/Library/Developer/CoreSimulator/Devices/$UDID/data/Library/TCC/TCC.db" \
            "INSERT OR REPLACE INTO access (service, client, client_type, auth_value, auth_reason, auth_version, flags)
             VALUES ('kTCCServiceKeyboardNetwork', '$app.keyboard', 0, 2, 3, 1, 0)"
          ;;
        light | dark) simctl ui "$UDID" appearance "$what" ;;
        text) simctl ui "$UDID" content_size "$value" ;;
        # Again and again, as the first sound may come late.
        say)
          while true; do afplay "$audio/$value.wav"; sleep 1; done &
          speaker=$!
          ;;
        quiet)
          kill "$speaker"
          killall afplay
          ;;
        part) reply=$(find "$(packs)" -name "*.part" -exec stat -f %z {} \; | head -1) ;;
        network) network "$value" ;;
        disk) disk "$value" ;;
      esac >&2
      echo "$reply" > "$folder/answer.new"
      mv "$folder/answer.new" "$folder/answer"
    fi
    sleep 0.1
  done
}

sudo pfctl -q -E
serve 2> "$out/served.txt" &
server=$!
trap 'kill $server; network up; network on; sudo pfctl -q -d' EXIT

export TEST_RUNNER_FIRST_START=$folder
xcodebuild test-without-building -project ios/Loquara.xcodeproj -scheme FirstStart -destination "id=$UDID" \
  ${ONLY:+"-only-testing:FirstStartTests/FirstStartTests/$ONLY"} \
  -derivedDataPath ios/build -resultBundlePath "$folder/result.xcresult" \
  -test-timeouts-enabled YES -maximum-test-execution-time-allowance 900 2>&1 |
  tee "$out/tests.txt" | grep -E "Test Case|error:|FIRST:|Executed|\*\* "
passed=${PIPESTATUS[0]}
xcrun xcresulttool export attachments --path "$folder/result.xcresult" --output-path "$folder/pictures"
jq -r '.[] | .testIdentifier as $test | .attachments[] | [.exportedFileName, .suggestedHumanReadableName, $test] | @tsv' \
  "$folder/pictures/manifest.json" |
  while IFS=$'\t' read -r file name test; do
    name=${name%%_0_*}
    [ "$name" = end ] && name="end-$(basename "$test" "()")"
    case $file in *.png) cp "$folder/pictures/$file" "$out/$name.png" ;; esac
  done
simctl spawn "$UDID" log show --last 60m --predicate 'subsystem == "io.loquara.mobile"' --style compact > "$out/log.txt"
exit "$passed"
