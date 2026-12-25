#!/bin/bash
# A simulator that has just started keeps GitHub's small Macs overloaded for about five minutes with
# things this app never uses, and slow taps and swipes then get lost. This turns those off, and waits
# until the Mac has time to spare. Nothing about Photos, Bluetooth, Wi-Fi or permissions is touched.
# Usage: Tools/calm-simulator.sh <simulator id>
set -euo pipefail
sim=$1

# News, Health, Siri, widgets, shops, search, calendars and so on.
services="activityawardsd activitysharingd ap.adprivacyd ap.promotedcontentd appstored apsd
    assistant_cdmd assistantd calaccessd chronod corespeechd financed fitcore fitnesscoachingd
    fitnessintelligenced gamed generativeexperiencesd geoanalyticsd healthappd healthd homed
    homeeventsd intelligenceplatformd intelligencetasksd itunescloudd itunesstored Maps.mapssyncd
    mediaanalysisd modelcatalogd modelmanagerd nanotimekitcompaniond navd newsd parsec-fbf parsecd
    passd photoanalysisd remindd routined searchd siri.context.service siriactionsd siriinferenced
    siriknowledged sirittsd sleepd spotlightknowledged.updater suggestd textunderstandingd
    translationd triald tvremoted voicebankingd weatherd"

SECONDS=0
# Some aren't running, or aren't in this version of iOS. That's fine.
# shellcheck disable=SC2086
printf '%s\n' $services | xargs -P 8 -I '{}' xcrun simctl spawn "$sim" launchctl bootout 'system/com.apple.{}' >/dev/null 2>&1 || true
echo "Turned off what isn't needed, ${SECONDS}s"

for _ in $(seq 20); do
    idle=$(top -l 2 -n 0 -s 3 | awk '/CPU usage/ { idle = $7 } END { print int(idle) }')
    [ "$idle" -lt 25 ] || break
done
echo "The Mac is ${idle}% idle, ${SECONDS}s"
