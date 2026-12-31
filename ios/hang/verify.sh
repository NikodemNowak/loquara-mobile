# The real script, without the tests that have nothing to do with the keyboard.
S="xcrun simctl"; T=-skip-testing:QATests/QATests; mkdir -p rounds
RUNTIME=$($S list runtimes | grep -oE "com.apple.CoreSimulator.SimRuntime.iOS-[0-9]+-[0-9]+" | tail -1)
sed "s#-retry-tests-on-failure#$T/testHang $T/test0Settings $T/test3Screens $T/test5ControlCenter $T/testARecordsWhileLocked $T/testBForeignURLDoesNotRecord &#" ios/qa.sh > ios/qa-short.sh
for N in $(seq 1 $ROUNDS); do
  export UDID=$($S create "QA $N" "iPhone 17 Pro" $RUNTIME); rm -rf qa-out
  bash ios/qa-short.sh > round.log 2>&1; echo "=== $LINK round $N: exit $?"
  grep -E "Test Case|QA:|animations complete|error:|exceeded" qa-out/xcodebuild.txt
  mv round.log qa-out/; mv qa-out rounds/$N; $S shutdown $UDID; $S delete $UDID
done
mv rounds qa-out
