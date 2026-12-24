#!/bin/zsh
# Type-checks the whole app on a Mac without Xcode, using the Mac Catalyst parts of Apple's command
# line tools. GitHub Actions still does the real iPhone build. Give file names to check only those.
set -e
cd "${0:A:h}/.."
SDK=$(xcrun --show-sdk-path)
swiftc -typecheck -swift-version 5 -target arm64-apple-ios17.0-macabi -sdk "$SDK" \
  -Fsystem "$SDK/System/iOSSupport/System/Library/Frameworks" -I "$SDK/System/iOSSupport/usr/lib/swift" \
  ${@:-GRTransfer/**/*.swift}
