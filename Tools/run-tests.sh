#!/bin/bash
# Runs tests that are already built, on the simulator that Tools/start-simulator.sh starts.
# Usage: SIM_ID=... Tools/run-tests.sh <unit | name of a walkthrough>...
# "unit" has to come after a walkthrough that transfers something, because the large batch needs
# access to Photos and can't answer iOS's question itself.
# Every one runs, even after a failure, so one run shows everything there is to fix.
set -euo pipefail
cd "$(dirname "$0")/.."
app=com.aguoguoguo.GRTransfer

for _ in $(seq 900); do [ -s /tmp/simulator.done ] && break || sleep 1; done
cat /tmp/simulator.log
[ "$(cat /tmp/simulator.done)" = 0 ] || { echo "::error::The simulator didn't start"; exit 1; }
xctestrun=$(ls DerivedData/Build/Products/*.xctestrun)

failed=0
for test in "$@"; do
    if [ "$test" = unit ]; then
        only=GRTransferTests
    else
        # Starts with a new app, and only what it needs.
        only=GRTransferUITests/WalkthroughTests/$test
        xcrun simctl uninstall "$SIM_ID" "$app" || true
        Tools/seed_walkthrough.sh "$SIM_ID" "$test"
    fi
    xcodebuild test-without-building -xctestrun "$xctestrun" \
        -destination "platform=iOS Simulator,id=$SIM_ID" \
        -only-testing:"$only" -resultBundlePath "build/$test.xcresult" || { failed=1; echo "::error::$test failed"; }
done
exit $failed
