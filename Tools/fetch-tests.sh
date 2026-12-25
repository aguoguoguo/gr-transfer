#!/bin/bash
# GitHub Actions only. Waits for the "build" job of the same run to upload the app and its tests, and
# unpacks them. The simulator starts meanwhile, which is why the jobs don't simply follow each other.
set -euo pipefail
cd "$(dirname "$0")/.."
products=DerivedData/Build/Products
runs="repos/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"

SECONDS=0
until gh run download "$GITHUB_RUN_ID" --name simulator-app --dir build 2>/tmp/fetch.log; do
    result=$(gh api "$runs/attempts/$GITHUB_RUN_ATTEMPT/jobs" --jq '.jobs[] | select(.name == "build") | .conclusion' || true)
    case $result in
        failure | cancelled | timed_out) echo "::error::Nothing to test: the build job didn't work."; exit 1 ;;
    esac
    if [ "$SECONDS" -gt 480 ]; then
        # GitHub runs five Macs at a time. If other runs have them all, the build job may never get one.
        echo "No build after 8 minutes, so building it here. Last answer: $(cat /tmp/fetch.log)"
        exec Tools/build-tests.sh
    fi
    sleep 5
done
mkdir -p "$products"
tar -C "$products" -xzf build/simulator-app.tgz
echo "Got the build after ${SECONDS}s"
