#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
#
# device-preview/android.sh — called by the Device preview workflow in the
# development container, with `build`, then (emulator running, ANDROID_SERIAL
# set) with `install`.
set -euo pipefail

apk=androidApp/build/outputs/apk/debug/androidApp-debug.apk

case "${1:-}" in
    build)   ./gradlew --no-daemon --console=plain :androidApp:assembleDebug ;;
    install) adb install -r -t "$apk" ;;
    *)       echo "usage: $0 build|install" >&2; exit 2 ;;
esac
