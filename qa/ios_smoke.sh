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
T=~/Library/Developer/CoreSimulator/Devices/$UDID/data/Library/TCC/TCC.db
for C in $A $A.keyboard; do sqlite3 "$T" "INSERT OR REPLACE INTO access (service,client,client_type,auth_value,auth_reason,auth_version) VALUES ('kTCCServiceKeyboardNetwork','$C',0,2,2,1);"; done; sqlite3 "$T" "select service,client,auth_value from access"
$S spawn $UDID defaults write -g AppleKeyboards -array "en_US@sw=QWERTY;hw=Automatic" "$A.keyboard"
( while true; do afplay qa/pl.wav; sleep 1; done ) & P=$!
# Cold start by deep link: same path as the Action Button intent
$S openurl $UDID "loquara://record/toggle?source=keyboard"; sleep 1; $S io $UDID screenshot $O/02_cold_1s.png; sleep 9; $S io $UDID screenshot $O/03_cold_recording.png
$S openurl $UDID "loquara://record/stop"; sleep 5; $S io $UDID screenshot $O/04_cold_result.png
cat "$G/Loquara/history.json"; echo
set +e
xcodebuild test-without-building -project ios/Loquara.xcodeproj -scheme Loquara -destination "id=$UDID" -derivedDataPath ios/build -resultBundlePath $O/r.xcresult 2>&1 | grep -E "Test Case|error:|QA:|Executed|\*\* " | tee $O/tests.txt
kill $P
xcrun xcresulttool export attachments --path $O/r.xcresult --output-path $O/shots; rm -rf $O/r.xcresult
cat "$G/Loquara/history.json" | head -c 3000; echo
$S spawn $UDID log show --last 8m --predicate 'process CONTAINS "Loquara"' --style compact 2>/dev/null | grep -iE "avfaudio|error|fault|exception" | tail -60 > $O/log.txt
cp ~/Library/Logs/DiagnosticReports/Loquara* $O/ 2>/dev/null
ls $O; true
