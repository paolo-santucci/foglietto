#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
#
# device-preview/ios.sh — called by the Device preview workflow on the macOS
# runner, with `build`, then (simulator booted, DEVICE_PREVIEW_UDID set) with
# `install`.
set -euo pipefail

derived=.device-preview-out/derived-data

case "${1:-}" in
    build)
        ./gradlew --no-daemon --console=plain :shared:assembleSharedReleaseXCFramework
        xcodebuild build -quiet \
            -project iosApp/iosApp.xcodeproj -scheme iosApp -configuration Debug \
            -destination 'generic/platform=iOS Simulator' \
            -derivedDataPath "$derived" CODE_SIGNING_ALLOWED=NO
        ;;
    install)
        xcrun simctl install "$DEVICE_PREVIEW_UDID" \
            "$derived/Build/Products/Debug-iphonesimulator/iosApp.app"
        ;;
    *) echo "usage: $0 build|install" >&2; exit 2 ;;
esac
