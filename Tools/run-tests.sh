#!/bin/bash
# Runs tests that are already built, on a simulator that's starting or running.
# Usage: SIM_ID=... Tools/run-tests.sh <unit | name of a walkthrough>...
# "unit" has to come after a walkthrough that transfers something, because the large batch needs
# access to Photos and can't answer iOS's question itself.
# Every one runs, even after a failure, so one run shows everything there is to fix.
set -euo pipefail
cd "$(dirname "$0")/.."
app=com.aguoguoguo.GRTransfer

xcrun simctl bootstatus "$SIM_ID" -b | tail -1
xcrun simctl status_bar "$SIM_ID" override --time 9:41 || true
echo "The simulator is ready"
Tools/calm-simulator.sh "$SIM_ID"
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
