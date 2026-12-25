#!/usr/bin/env bash
set -euo pipefail
./gradlew --no-daemon --console=plain :shared:assembleSharedReleaseXCFramework
xcodebuild build -quiet -project iosApp/iosApp.xcodeproj -scheme iosApp -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath store-assets/build/dd CODE_SIGNING_ALLOWED=NO
rm -rf store-assets/capture/App.app
cp -R store-assets/build/dd/Build/Products/Debug-iphonesimulator/iosApp.app store-assets/capture/App.app
