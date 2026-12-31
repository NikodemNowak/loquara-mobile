set -x
O=$PWD/qa-out; mkdir -p $O; A=io.loquara.mobile; S="xcrun simctl"
$S shutdown $UDID; $S boot $UDID; $S bootstatus $UDID -b >/dev/null
APP=ios/build/Build/Products/Debug-iphonesimulator/Loquara.app
$S uninstall $UDID $A; $S install $UDID $APP; $S privacy $UDID grant microphone $A
G=$($S get_app_container $UDID $A group.io.loquara.mobile); echo "GROUP=$G"
SKIP=""
if [ "$LINK" = keychain ]; then
  [ -z "$G" ] || echo "::warning::the App Group is still there"
  G="$($S get_app_container $UDID $A data)/Library/Application Support"
  # Old settings lie in the App Group.
  SKIP="-skip-testing:QATests/QATests/test3Screens"
fi
mkdir -p "$G/Loquara" "$G/models/tinyasr-pl"; echo x > "$G/models/tinyasr-pl/model.tzf"
NOW=$(( $(date +%s) - 978307200 ))
echo "[{\"id\":\"b\",\"text\":\"old note two\",\"durationMs\":2000,\"decodeMs\":30,\"createdAt\":$((NOW-90000))},{\"id\":\"a\",\"text\":\"old note one\",\"durationMs\":61000,\"decodeMs\":30,\"createdAt\":$((NOW-900000))}]" > "$G/Loquara/history.json"
$S spawn $UDID defaults write group.io.loquara.mobile dummy 1 || true
P="$G/Library/Preferences/group.io.loquara.mobile"
$S spawn $UDID defaults write "$P" vocabulary -array "Łódź" "TinyASR"; $S spawn $UDID defaults write "$P" language pl
( while true; do afplay crates/loquara-core/tests/audio/pl.wav; sleep 1; done ) & L=$!
set +e
xcodebuild test-without-building -project ios/Loquara.xcodeproj -scheme QA $SKIP -retry-tests-on-failure -test-iterations 2 -test-timeouts-enabled YES -maximum-test-execution-time-allowance 300 -destination "id=$UDID" -derivedDataPath ios/build -resultBundlePath $O/r.xcresult 2>&1 | tee $O/xcodebuild.txt | grep -E "Test Case|error:|QA:|Executed|\*\* "
# Once: does the page hear anything in an app?
TEST_RUNNER_LOQUARA_LOOPBACK=1 xcodebuild test-without-building -project ios/Loquara.xcodeproj -scheme Loquara -destination "id=$UDID" -derivedDataPath ios/build -only-testing:LoquaraKeyboardTests/WebCaptureControl 2>&1 | tee $O/control.txt | grep -E "Test Case|error:|QA:|\*\* "
kill $L
xcrun xcresulttool export attachments --path $O/r.xcresult --output-path $O/shots; rm -rf $O/r.xcresult; ls -la "$G/inbox"
ls -laR "$G" | grep -v Library | head -40; cat "$G/settings.json"; echo
D=$($S get_app_container $UDID $A data)/Library/Application\ Support; ls -la "$D" "$G/packs"
sqlite3 "$D/notes.db" "select id,text,created_at,duration_ms,language,length(trace) from notes"
shot() { $S terminate $UDID $A; $S launch $UDID $A "${@:2}"; sleep 4; $S io $UDID screenshot $O/$1.png; }
$S ui $UDID appearance dark; shot 90_dark
$S ui $UDID appearance light; shot 91_polish -AppleLanguages "(pl)"
$S ui $UDID content_size accessibility-extra-large; shot 92_large -AppleLanguages "(pl)"
$S ui $UDID content_size large; $S ui $UDID appearance dark
$S terminate $UDID $A; $S io $UDID recordVideo --codec h264 --force $O/return.mp4 & V=$!; sleep 2; $S launch $UDID $A -demo return -AppleLanguages "(pl)"; sleep 20; kill -INT $V; wait $V
$S ui $UDID appearance light; $S terminate $UDID $A; $S launch $UDID $A -demo return; sleep 4; for N in 1 2 3 4 5; do $S io $UDID screenshot $O/93_return_$N.png; sleep 0.3; done
$S spawn $UDID log show --last 40m --predicate 'subsystem == "io.loquara.mobile"' --style compact | tee $O/own.txt
$S spawn $UDID log show --last 40m --predicate 'process CONTAINS "Loquara"' --style compact 2>/dev/null | grep -v xctest | grep -iE "io.loquara|avfaudio|fault|exception" | tail -120 > $O/log.txt
$S spawn $UDID log show --last 40m --predicate '(process CONTAINS[c] "shortcuts" OR process CONTAINS "linkd" OR process CONTAINS "siriactionsd" OR process == "SpringBoard") AND eventMessage CONTAINS "loquara"' --style compact 2>/dev/null | tail -400 > $O/intent.txt
cp ~/Library/Logs/DiagnosticReports/Loquara* $O/ 2>/dev/null
python3 - <<'P'
import json,shutil,os
for d in ['qa-out/shots']:
  for t in json.load(open(d+'/manifest.json')):
    for a in t['attachments']:
        n=a.get('suggestedHumanReadableName','x')
        shutil.move(d+'/'+a['exportedFileName'],'qa-out/'+n.split('_0_')[0]+'.png' if n.endswith('.png') else 'qa-out/'+a['exportedFileName'])
P
! grep -q "TEST EXECUTE FAILED" $O/xcodebuild.txt
