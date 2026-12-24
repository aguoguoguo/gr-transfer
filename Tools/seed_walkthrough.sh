#!/bin/bash
# Puts the app where the walkthroughs before this one would have left it, so one can run alone.
# Usage: Tools/seed_walkthrough.sh <simulator id> <test1Photos|test2Transfers|test3Edges>
set -euo pipefail
sim=$1 test=$2 app=com.aguoguoguo.GRTransfer

case $test in
    test1Photos) exit 0 ;; # starts with a new app
    test2Transfers) saved="1 2 3 4 5 6 7 8 9" ;;
    test3Edges) saved="1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 21 22 23" ;;
    *) echo "unknown walkthrough: $test" >&2; exit 1 ;;
esac

xcrun simctl install "$sim" DerivedData/Build/Products/Debug-iphonesimulator/GRTransfer.app
xcrun simctl privacy "$sim" grant photos "$app"
xcrun simctl spawn "$sim" defaults write "$app" connectedBefore -bool true
folder="$(xcrun simctl get_app_container "$sim" "$app" data)/Library/Application Support"
mkdir -p "$folder"

for n in $saved; do
    # The fake camera's first five photos are in the first folder.
    [ "$n" -le 5 ] && camera_folder=100RICOH || camera_folder=101RICOH
    printf '{"id":"%s/R%07d.JPG","size":"XS"}\n' "$camera_folder" $((1000 + n))
done > "$folder/transferred.jsonl"

skipped='"101RICOH/R0001020.JPG"'
[ "$test" = test2Transfers ] && skipped="$skipped,\"101RICOH/R0001021.JPG\""
printf '{"favourites":["101RICOH/R0001021.JPG"],"skipped":[%s],"waiting":[],"failed":[],"history":[]}' "$skipped" > "$folder/library.json"
