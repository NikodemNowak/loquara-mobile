# Repeats the first showing of a keyboard on new simulators.
O=$PWD/qa-out; mkdir -p $O; S="xcrun simctl"; A=io.loquara.mobile
RUNTIME=$($S list runtimes | grep -oE "com.apple.CoreSimulator.SimRuntime.iOS-[0-9]+-[0-9]+" | sort -t- -k2,2n -k3,3n | tail -1); csrutil status
( while true; do afplay crates/loquara-core/tests/audio/pl.wav; sleep 1; done ) &
T=-only-testing:QATests/QATests
for N in $(seq 1 $ROUNDS); do
  D=$($S create "QA $N" "iPhone 17 Pro" $RUNTIME) || exit 1; $S boot $D; $S bootstatus $D -b >/dev/null
  $S install $D ios/build/Build/Products/Debug-iphonesimulator/Loquara.app; $S privacy $D grant microphone $A
  case $CASE in
    none) RUN="$T/testHang";;
    system) RUN="$T/testHang"
      $S spawn $D defaults write -g AppleKeyboards -array "en_US@sw=QWERTY;hw=Automatic" "pl@sw=QWERTY-Polish;hw=Automatic" "emoji@sw=Emoji"
      $S shutdown $D; $S boot $D; $S bootstatus $D -b >/dev/null;;
    settings) RUN="$T/test0Settings $T/testHang";;
    defaults) RUN="$T/testHang"
      $S spawn $D defaults write -g AppleKeyboards -array "en_US@sw=QWERTY;hw=Automatic" "emoji@sw=Emoji" "io.loquara.mobile.keyboard"
      $S shutdown $D; $S boot $D; $S bootstatus $D -b >/dev/null;;
    ours) RUN="$T/test6EnableKeyboard $T/testHang";;
    full) RUN="$T/test1Onboarding $T/test2Record $T/test5ControlCenter $T/test6EnableKeyboard $T/testHang";;
  esac
  L=$O/round$N.txt; : > $L
  xcodebuild test-without-building -project ios/Loquara.xcodeproj -scheme QA $RUN -destination "id=$D" -derivedDataPath ios/build > $L 2>&1 & X=$!
  BEGAN=$(date "+%Y-%m-%d %H:%M:%S"); LAST=""; SINCE=$SECONDS; DUMPS=0
  while kill -0 $X 2>/dev/null; do
    sleep 2; NOW=$(tail -1 $L)
    [ "$NOW" = "$LAST" ] || { LAST=$NOW; SINCE=$SECONDS; }
    if [[ "$NOW" == *"MobileAddressBook to idle"* ]] && [ $((SECONDS-SINCE)) -ge 15 ] && [ $DUMPS -lt 1 ]; then
      DUMPS=$((DUMPS+1)); SINCE=$((SECONDS+60)); uptime
      ps axo pid,pcpu,command | grep -E "LoquaraKeyboard|Contacts.app|InputUI" | grep -v grep | tee $O/round$N-ps$DUMPS.txt
      $S io $D screenshot $O/round$N-stuck$DUMPS.png
      for P in Contacts; do
        ID=$(pgrep -x $P | tail -1); [ -z "$ID" ] || sudo perl -e 'alarm 400; exec @ARGV' xcrun lldb -b -p $ID -s ios/hang/dump.lldb > $O/round$N-$P$DUMPS.txt 2>&1
      done
    fi
  done
  [ $DUMPS = 0 ] || $S spawn $D log show --start "$BEGAN" --debug --info --predicate 'process == "Contacts" OR process == "InputUI" OR process == "kbd" OR process == "pkd" OR eventMessage CONTAINS "loquara"' --style compact 2>&1 | gzip > $O/round$N-log.gz
  echo "=== $CASE $LINK round $N"; grep -E "Test Case|QA:|animations complete|error:" $L
  $S spawn $D log show --last 20m --predicate 'subsystem == "io.loquara.mobile" AND process == "LoquaraKeyboard"' --style compact | head -5 | tee $O/round$N-own.txt
  grep -h HANGDUMP $O/round$N-*[12].txt 2>/dev/null | cut -c1-500
  $S shutdown $D; $S delete $D
done
kill %1; true
