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
$S spawn $UDID log stream --level debug --style compact --predicate '(subsystem == "com.apple.WebKit" AND (category IN {"WebRTC","Media","MediaStream","MediaCaptureSources","WebAudio","AudioSession","ProcessCapabilities"} OR eventMessage CONTAINS[c] "capture" OR eventMessage CONTAINS[c] "microphone")) OR (process == "tccd" AND (eventMessage CONTAINS "loquara" OR eventMessage CONTAINS "WebKit")) OR subsystem == "io.loquara.mobile" OR (process CONTAINS "WebKit" AND subsystem CONTAINS "audio")' > $O/webkit-log.txt 2>&1 &
$S spawn $UDID log stream --level debug --style compact --predicate '(process CONTAINS[c] "shortcuts" OR process IN {"linkd","siriactionsd","BackgroundShortcutRunner","appintentsd"}) AND (subsystem CONTAINS[c] "appintents" OR subsystem CONTAINS[c] "shortcuts" OR subsystem CONTAINS[c] "siri" OR subsystem CONTAINS "link" OR eventMessage CONTAINS[c] "loquara" OR messageType >= 16)' > $O/shortcuts-log.txt 2>&1 &
xcodebuild test-without-building -project ios/Loquara.xcodeproj -scheme QA -destination "id=$UDID" -derivedDataPath ios/build -only-testing:QATests/QATests/test1Onboarding -only-testing:QATests/QATests/test5ShortcutsIntent -only-testing:QATests/QATests/test6EnableKeyboard -only-testing:QATests/QATests/test7Diagnostics -resultBundlePath $O/r.xcresult 2>&1 | tee $O/xcodebuild.txt | grep -E "Test Case|error:|QA:|Executed|\*\* "
$S spawn $UDID defaults write "$P" keyboardRecognitionInBuild 3
xcodebuild test-without-building -project ios/Loquara.xcodeproj -scheme QA -destination "id=$UDID" -derivedDataPath ios/build -only-testing:QATests/QATests/test8KeyboardUsesTheApp -resultBundlePath $O/r8.xcresult 2>&1 | tee -a $O/xcodebuild.txt | grep -E "Test Case|error:|QA:|Executed|\*\* "
kill $L
xcrun xcresulttool export attachments --path $O/r.xcresult --output-path $O/shots; xcrun xcresulttool export attachments --path $O/r8.xcresult --output-path $O/shots8; rm -rf $O/r.xcresult $O/r8.xcresult; ls -la "$G/inbox"
ls -laR "$G" | grep -v Library | head -40; cat "$G/settings.json"; echo
D=$($S get_app_container $UDID $A data)/Library/Application\ Support; ls -la "$D" "$G/packs"
sqlite3 "$D/notes.db" "select id,text,created_at,duration_ms,language,length(trace) from notes"
shot() { $S terminate $UDID $A; $S launch $UDID $A "${@:2}"; sleep 4; $S io $UDID screenshot $O/$1.png; }
$S ui $UDID appearance dark; shot 70_dark
$S ui $UDID appearance light; shot 71_polish -AppleLanguages "(pl)"
$S ui $UDID content_size accessibility-extra-large; shot 72_large -AppleLanguages "(pl)"
$S spawn $UDID log show --last 20m --predicate 'subsystem == "io.loquara.mobile"' --style compact | tee $O/own.txt
$S spawn $UDID log show --last 15m --predicate 'process CONTAINS "Loquara"' --style compact 2>/dev/null | grep -v xctest | grep -iE "io.loquara|avfaudio|fault|exception" | tail -120 > $O/log.txt
$S spawn $UDID log show --last 15m --predicate '(process CONTAINS[c] "shortcuts" OR process CONTAINS "linkd" OR process CONTAINS "siriactionsd" OR process == "SpringBoard") AND eventMessage CONTAINS "loquara"' --style compact 2>/dev/null | tail -400 > $O/intent.txt
cp ~/Library/Logs/DiagnosticReports/Loquara* $O/ 2>/dev/null
python3 - <<'P'
import json,shutil,os
for d in ['qa-out/shots','qa-out/shots8']:
  for t in json.load(open(d+'/manifest.json')):
    for a in t['attachments']:
        n=a.get('suggestedHumanReadableName','x')
        shutil.move(d+'/'+a['exportedFileName'],'qa-out/'+n.split('_0_')[0]+'.png' if n.endswith('.png') else 'qa-out/'+a['exportedFileName'])
P
! grep -qE "Test Case.*failed" $O/xcodebuild.txt
