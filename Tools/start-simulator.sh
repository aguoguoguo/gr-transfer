#!/bin/bash
# Starts a simulator and waits until it's calm. Its exit code ends up in /tmp/simulator.done, so this
# can run in the background while something else happens. Tools/run-tests.sh waits for it.
# Usage: Tools/start-simulator.sh <simulator id>
#
# A new simulator normally keeps GitHub's small Macs overloaded for five minutes or more with things
# this app never uses. Tests then run at half speed, and taps and swipes get lost. Turning a few of
# those off while it's still starting avoids most of that. Photos, Bluetooth, Wi-Fi and permissions
# stay as they are.
set -euo pipefail
sim=$1
trap 'echo $? > /tmp/simulator.done' EXIT

# Push messages, widgets (News, Health, Fitness, Calendar), Apple Intelligence, Siri and search.
unneeded="apsd chronod intelligenceplatformd healthd searchd assistantd triald"
turn_off() {
    # shellcheck disable=SC2086
    printf '%s\n' $unneeded | xargs -P 8 -I '{}' xcrun simctl spawn "$sim" launchctl bootout 'system/com.apple.{}' >/dev/null 2>&1 || true
}

SECONDS=0
xcrun simctl boot "$sim"
turn_off # waits by itself until the simulator can be told
xcrun simctl bootstatus "$sim" -b | tail -1
echo "Started, ${SECONDS}s"
turn_off # any that weren't running yet
xcrun simctl status_bar "$sim" override --time 9:41 || true

# Not for ever: some Macs are slow, but the tests have generous waits.
until [ "$SECONDS" -gt 300 ]; do
    idle=$(top -l 2 -n 0 -s 2 | awk '/CPU usage/ { idle = $7 } END { print int(idle) }')
    [ "$idle" -lt 25 ] || break
done
echo "The Mac is ${idle:-0}% idle, ${SECONDS}s"
