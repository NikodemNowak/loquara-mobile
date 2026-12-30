# Takes the pictures and films of the design workflow.
set -x
O=$PWD/out; S="xcrun simctl"
$S bootstatus $UDID -b >/dev/null
$S status_bar $UDID override --time 9:41 --batteryState charged --batteryLevel 100 --wifiBars 3
$S install $UDID ios/build/Build/Products/Debug-iphonesimulator/Loquara.app
$S privacy $UDID grant microphone io.loquara.mobile

run() { # name, look, tests...
  local NAME=$1; export TEST_RUNNER_LOOK=$2; shift 2
  xcodebuild test-without-building -retry-tests-on-failure -test-iterations 2 -project ios/Loquara.xcodeproj -scheme Design -destination "id=$UDID" -derivedDataPath ios/build "${@/#/-only-testing:}" -resultBundlePath $O/$NAME.xcresult 2>&1 | tee -a $O/tests.txt | grep -E "Test Case|error:|DESIGN:|Executed"
  xcrun xcresulttool export attachments --path $O/$NAME.xcresult --output-path $O/$NAME-shots; mv $O/$NAME.xcresult $RUNNER_TEMP/
}
watch() { # name, look: the Live Activity with a film, its memory and what the system says about it
  $S io $UDID recordVideo --codec h264 --force $O/$1.mov & local P=$!
  (while :; do date +%T; ps -axo rss=,command= | grep -E "LoquaraWidget.appex|SpringBoard.app/|chronod$" | grep -v grep | cut -c1-200; sleep 3; done) > $O/$1-memory.txt & local M=$!
  run $1 $2 $D/test4Activity
  kill $M; kill -INT $P; wait $P
  $S spawn $UDID log show --last 4m --style compact --predicate 'eventMessage CONTAINS[c] "loquara" OR process == "LoquaraWidget"' | grep -iE "archive|error|fault|exceed|too large|memory|budget" | cut -c1-400 | tail -300 > $O/$1-log.txt
}
film() { # name, demo
  $S terminate $UDID io.loquara.mobile
  $S io $UDID recordVideo --codec h264 --force $O/$1.mov & local P=$!; sleep 2
  $S launch $UDID io.loquara.mobile -demo $2 -AppleLanguages "(pl)" -AppleLocale pl_PL; sleep 14
  kill -INT $P; wait $P
}
D=DesignTests/DesignTests
# The settings are found by their English names. After that everything speaks Polish, extensions too.
run enable light $D/test6EnableKeyboard
$S spawn $UDID defaults write -g AppleLanguages -array pl-PL
$S spawn $UDID defaults write -g AppleLocale pl_PL
$S shutdown $UDID; $S bootstatus $UDID -b >/dev/null
$S status_bar $UDID override --time 9:41 --batteryState charged --batteryLevel 100 --wifiBars 3
sleep 20
# Trial
$S ui $UDID appearance dark
CONTAINERS=$(cd "$HOME/Library/Developer/CoreSimulator/Devices/$UDID/data" && pwd)
N=0
for WAVE in "wave 1 10000 1" "wave 1 40000 0" "wave 2 40000 1" "low 1 40000 1" "low 2 40000 0" "wave 0 10000 0"; do
  N=$((N+1)); export TEST_RUNNER_WAVE="$WAVE"; echo "TRIAL $N $WAVE" | tee -a $O/tests.txt
  START=$(date "+%Y-%m-%d %H:%M:%S"); touch $O/mark
  $S io $UDID recordVideo --codec h264 --force $O/trial$N.mov & P=$!
  (while :; do date +%T; ps -axo rss=,pid=,command= | grep -E "LoquaraWidget.appex|WidgetRenderer|MacOS/SpringBoard|/SpringBoard$|chronod$" | grep -v grep | sed -E 's/ \/.*\// /'; sleep 2; done) > $O/trial$N-memory.txt & M=$!
  run trial$N t$N $D/test8Wave
  kill $M; kill -INT $P; wait $P
  $S spawn $UDID log show --start "$START" --info --style compact --predicate 'process IN {"chronod", "LoquaraWidget", "liveactivitiesd", "WidgetRenderer"} OR (process == "SpringBoard" AND (subsystem CONTAINS "activity" OR subsystem CONTAINS "chrono" OR category CONTAINS "Activit" OR eventMessage CONTAINS "Loquara" OR eventMessage CONTAINS "loquara"))' > $O/trial$N-log.txt
  find "$CONTAINERS" -newer $O/mark -type f -size +40k \( -ipath "*chrono*" -o -ipath "*activit*" -o -ipath "*widget*" \) -exec ls -l {} + > $O/trial$N-files.txt
  $S spawn $UDID footprint -p LoquaraWidget > $O/trial$N-footprint.txt 2>&1 || footprint LoquaraWidget > $O/trial$N-footprint.txt 2>&1
done
cp ~/Library/Logs/DiagnosticReports/* $O/ 2>/dev/null
python3 - <<'P'
import glob, json, os, shutil
os.makedirs('out/shots', exist_ok=True)
for folder in glob.glob('out/*-shots'):
    for test in json.load(open(folder + '/manifest.json')):
        for a in test['attachments']:
            name = a.get('suggestedHumanReadableName', a['exportedFileName']).split('_0_')[0]
            ext = os.path.splitext(a['exportedFileName'])[1]
            if ext in ('.png', '.jpg', '.jpeg', '.heic'):
                shutil.move(folder + '/' + a['exportedFileName'], 'out/shots/' + name + ext)
P
ls out/shots
