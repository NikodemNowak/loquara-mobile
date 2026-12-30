set -x
O=qa/out; mkdir -p $O; A=io.loquara.mobile; S="xcrun simctl"
APP=ios/build/Build/Products/Debug-iphonesimulator/Loquara.app
$S bootstatus $UDID -b >/dev/null
$S install $UDID $APP
$S get_app_container $UDID $A groups | tee $O/groups.txt
$S launch $UDID $A; sleep 5; $S io $UDID screenshot $O/01_no_model.png
G=$($S get_app_container $UDID $A group.io.loquara.mobile || true); echo "GROUP=$G"
D="$G/models/tinyasr-pl"; mkdir -p "$D"
B=https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models
curl -sL $B/pl-cs-sk.tzf.gz | gunzip > "$D/model.tzf"; curl -sL $B/silero_vad.onnx.gz | gunzip > "$D/silero_vad.onnx"; ls -la "$D"
$S terminate $UDID $A
$S privacy $UDID grant microphone $A
( while true; do afplay qa/pl.wav; sleep 1; done ) & P=$!
set +e
xcodebuild test-without-building -only-testing:QATests/QATests/test1bEnableKeyboard -only-testing:QATests/QATests/test4Keyboard -project ios/Loquara.xcodeproj -scheme Loquara -destination "id=$UDID" -derivedDataPath ios/build -resultBundlePath $O/r.xcresult 2>&1 | tee $O/xcodebuild.txt | grep -E "Test Case|error:|QA:|Executed|\*\* " | tee $O/tests.txt
kill $P
xcrun xcresulttool export attachments --path $O/r.xcresult --output-path $O/shots; rm -rf $O/r.xcresult
cat "$G/Loquara/history.json" | head -c 3000; echo
$S spawn $UDID log show --last 8m --predicate 'process CONTAINS "Loquara"' --style compact 2>/dev/null | grep -v xctest | grep -iE "avfaudio|error|fault|exception" | tail -60 > $O/log.txt
$S spawn $UDID log show --last 9m --predicate 'process == "linkd" OR process == "Shortcuts" OR process CONTAINS "BackgroundShortcut" OR subsystem CONTAINS "appintents"' --style compact 2>/dev/null | grep -iE 'loquara|unable|error|denied' | grep -v xctest | tail -150 > $O/intent_log.txt
cp ~/Library/Logs/DiagnosticReports/Loquara* $O/ 2>/dev/null
ls $O; true
