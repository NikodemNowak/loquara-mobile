set -x
O=$PWD/qa-out; mkdir -p $O; A=io.loquara.mobile; S="xcrun simctl"
$S shutdown $UDID; $S boot $UDID; $S bootstatus $UDID -b >/dev/null
APP=ios/build/Build/Products/Debug-iphonesimulator/Loquara.app
$S uninstall $UDID $A; $S install $UDID $APP; $S privacy $UDID grant microphone $A
G=$($S get_app_container $UDID $A group.io.loquara.mobile); echo "GROUP=$G"
mkdir -p "$G/Loquara" "$G/models/tinyasr-pl"; echo x > "$G/models/tinyasr-pl/model.tzf"
NOW=$(( $(date +%s) - 978307200 ))
echo "[{\"id\":\"b\",\"text\":\"old note two\",\"durationMs\":2000,\"decodeMs\":30,\"createdAt\":$((NOW-90000))},{\"id\":\"a\",\"text\":\"old note one\",\"durationMs\":61000,\"decodeMs\":30,\"createdAt\":$((NOW-900000))}]" > "$G/Loquara/history.json"
$S spawn $UDID defaults write group.io.loquara.mobile dummy 1 || true
P="$G/Library/Preferences/group.io.loquara.mobile"
$S spawn $UDID defaults write "$P" vocabulary -array "Łódź" "TinyASR"; $S spawn $UDID defaults write "$P" language pl
( while true; do afplay crates/loquara-core/tests/audio/pl.wav; sleep 1; done ) & L=$!
set +e
xcodebuild test-without-building -project ios/Loquara.xcodeproj -scheme QA -retry-tests-on-failure -test-iterations 2 -only-testing:QATests/QATests/test1Onboarding -only-testing:QATests/QATests/test2Record -only-testing:QATests/QATests/test6EnableKeyboard -destination "id=$UDID" -derivedDataPath ios/build -resultBundlePath $O/r.xcresult 2>&1 | tee $O/xcodebuild.txt | grep -E "Test Case|error:|QA:|Executed|\*\* "
# TEMPORARY
for TRY in 1 2 3; do sleep 20; grep -q "Test Case" $O/seven.txt 2>/dev/null && break; rm -rf $O/r7.xcresult; xcodebuild test-without-building -project ios/Loquara.xcodeproj -scheme QA -test-iterations 6 -only-testing:QATests/QATests/test7DictateFromTheKeyboard -destination "id=$UDID" -derivedDataPath ios/build -resultBundlePath $O/r7.xcresult 2>&1 | tee $O/seven.txt | grep -E "Test Case|error:|QA:"; done
xcrun xcresulttool export attachments --path $O/r7.xcresult --output-path $O/shots7; rm -rf $O/r7.xcresult
$S spawn $UDID log show --last 75m --info --predicate '(eventMessage CONTAINS "LoquaraKeyboard" OR eventMessage CONTAINS "io.loquara.mobile.keyboard") AND NOT process BEGINSWITH "Loquara"' --style compact > $O/system.txt 2>/dev/null
$S spawn $UDID log show --last 75m --info --predicate 'process == "LoquaraKeyboard"' --style compact 2>/dev/null | cut -c1-400 | tail -60000 > $O/keyboard.txt
ls -la ~/Library/Logs/DiagnosticReports | tee $O/reports.txt; find ~/Library/Logs/CrashReporter ~/Library/Logs/DiagnosticReports -iname '*.ips' -mmin -90 -exec cp {} $O/ \;
# Once: does the page hear anything in an app?
false && TEST_RUNNER_LOQUARA_LOOPBACK=1 xcodebuild test-without-building -project ios/Loquara.xcodeproj -scheme Loquara -destination "id=$UDID" -derivedDataPath ios/build -only-testing:LoquaraKeyboardTests/WebCaptureControl 2>&1 | tee $O/control.txt | grep -E "Test Case|error:|QA:|\*\* "
kill $L
xcrun xcresulttool export attachments --path $O/r.xcresult --output-path $O/shots; rm -rf $O/r.xcresult; ls -la "$G/inbox"
ls -laR "$G" | grep -v Library | head -40; cat "$G/settings.json"; echo
D=$($S get_app_container $UDID $A data)/Library/Application\ Support; ls -la "$D" "$G/packs"
sqlite3 "$D/notes.db" "select id,text,created_at,duration_ms,language,length(trace) from notes"
shot() { $S terminate $UDID $A; $S launch $UDID $A "${@:2}"; sleep 4; $S io $UDID screenshot $O/$1.png; }
$S ui $UDID appearance dark; shot 90_dark
$S ui $UDID appearance light; shot 91_polish -AppleLanguages "(pl)"
$S ui $UDID content_size accessibility-extra-large; shot 92_large -AppleLanguages "(pl)"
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
