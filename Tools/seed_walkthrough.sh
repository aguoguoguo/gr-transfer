#!/bin/bash
# Installs the app and puts it where a walkthrough expects it, as if the ones before it had just run.
# Usage: Tools/seed_walkthrough.sh <simulator id> <unit | name of a walkthrough>
set -euo pipefail
sim=$1 test=$2 app=com.aguoguoguo.GRTransfer

skipped=
case $test in
    test1Connect) exit 0 ;; # starts with a new app, and answers the question about Photos
    unit) saved= ;; # the large batch only needs access to Photos
    test2Photos) saved="1 2 3 4 5 6 7 8 9" ;;
    test3Transfers) saved="1 2 3 4 5 6 7 8 9" skipped='"101RICOH/R0001020.JPG","101RICOH/R0001021.JPG"' ;;
    test4Trouble | test5Edges) saved="1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 21 22 23" skipped='"101RICOH/R0001020.JPG"' ;;
    *) echo "unknown walkthrough: $test" >&2; exit 1 ;;
esac

xcrun simctl install "$sim" DerivedData/Build/Products/Debug-iphonesimulator/GRTransfer.app
xcrun simctl privacy "$sim" grant photos "$app"
[ "$test" != unit ] || exit 0

library="$(xcrun simctl get_app_container "$sim" "$app" data)/Library"
folder="$library/Application Support"
mkdir -p "$folder" "$library/Preferences"
plutil -create binary1 "$library/Preferences/$app.plist"
plutil -insert connectedBefore -bool true "$library/Preferences/$app.plist"

for n in $saved; do
    # The fake camera's first five photos are in the first folder.
    [ "$n" -le 5 ] && camera_folder=100RICOH || camera_folder=101RICOH
    printf '{"id":"%s/R%07d.JPG","size":"XS"}\n' "$camera_folder" $((1000 + n))
done > "$folder/transferred.jsonl"

favourites=
[ -z "$skipped" ] || favourites='"101RICOH/R0001021.JPG"' # both are picked in test2Photos
printf '{"favourites":[%s],"skipped":[%s],"waiting":[],"failed":[],"history":[]}' "$favourites" "$skipped" > "$folder/library.json"
