#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if ! xcrun --find xcodebuild >/dev/null 2>&1; then
    echo "A full Xcode installation is needed to compile iOS apps. Run the GitHub Actions build instead."
    exit 1
fi

if [[ ! -d "GRTransfer.xcodeproj" ]]; then
    if ! command -v xcodegen >/dev/null 2>&1; then
        echo "xcodegen is required to generate GRTransfer.xcodeproj (brew install xcodegen)."
        exit 1
    fi
    xcodegen generate
fi

mkdir -p build

MARKETING_VERSION="${MARKETING_VERSION:-1.0.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"

xcodebuild archive \
    -project GRTransfer.xcodeproj \
    -scheme GRTransfer \
    -configuration Release \
    -sdk iphoneos \
    -destination 'generic/platform=iOS' \
    -archivePath "$PWD/build/GRTransfer.xcarchive" \
    MARKETING_VERSION="$MARKETING_VERSION" \
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY='' \
    DEVELOPMENT_TEAM='' \
    ONLY_ACTIVE_ARCH=NO

app="$PWD/build/GRTransfer.xcarchive/Products/Applications/GRTransfer.app"
test -d "$app"

# An ad-hoc signature carries the Wi-Fi joining permission inside the binary. Some signers use the
# profile's permissions and ignore this, others keep only what the app already asks for. This covers both.
codesign --force --sign - --entitlements Config/GRTransfer.entitlements --generate-entitlement-der "$app"
codesign --verify --strict "$app"
codesign -d --entitlements - --xml "$app" | grep -q com.apple.developer.networking.HotspotConfiguration

package_dir=$(mktemp -d "$PWD/build/package.XXXXXX")
trap 'rm -rf "$package_dir"' EXIT
mkdir -p "$package_dir/Payload"
cp -R "$app" "$package_dir/Payload/"

output="$PWD/build/GRTransfer.ipa"
rm -f "$output"
(cd "$package_dir" && zip -qr "$output" Payload)
echo "Built $output — Flarestore signs it again when it installs."
