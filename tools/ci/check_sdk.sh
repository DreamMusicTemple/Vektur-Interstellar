#!/bin/sh
# check_sdk.sh — TestFlight / App Store builds of Vektur Interstellar use the iOS 27 SDK or later
# (Xcode 27+), like the other Vektur apps. The deployment target (minimum iOS 17) is unaffected.
MIN=${VK_MIN_SDK_MAJOR:-27}
ver=$(xcrun --sdk iphoneos --show-sdk-version)
major=$(printf '%s' "$ver" | cut -d. -f1)
xcodebuild -version
if [ "$major" -lt "$MIN" ]; then
  echo "::error::Built with the iOS $ver SDK. TestFlight builds of Vektur Interstellar need the iOS $MIN SDK or later (Xcode $MIN+)."
  exit 1
fi
echo "SDK check: iOS $ver (minimum $MIN) — ok"
