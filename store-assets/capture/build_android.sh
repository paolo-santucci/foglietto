#!/usr/bin/env bash
set -euo pipefail
./gradlew --no-daemon --console=plain :androidApp:assembleDebug
cp androidApp/build/outputs/apk/debug/androidApp-debug.apk store-assets/capture/app.apk
