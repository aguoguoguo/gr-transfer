#!/bin/bash
# Builds the app and its tests for any simulator, into build/simulator-app.tgz, which
# Tools/fetch-tests.sh unpacks on the Macs that run them. Doesn't name a simulator, because
# xcodebuild would wait minutes for it to start first.
set -euo pipefail
cd "$(dirname "$0")/.."
command -v xcodegen >/dev/null || brew install xcodegen
xcodegen generate
xcodebuild build-for-testing \
    -project GRTransfer.xcodeproj -scheme GRTransfer \
    -destination 'generic/platform=iOS Simulator' ARCHS=arm64 \
    -derivedDataPath DerivedData CODE_SIGNING_ALLOWED=NO | grep -E 'error:|warning:.*GRTransfer|\*\* '
mkdir -p build
tar -C DerivedData/Build/Products --exclude '*.swiftmodule' -czf build/simulator-app.tgz .
ls -lh build/simulator-app.tgz
