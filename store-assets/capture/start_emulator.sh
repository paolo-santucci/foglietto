#!/usr/bin/env bash
# Crea e avvia un emulatore API 35 senza finestra. Non accetta licenze: usa quelle già presenti sul runner.
set -euo pipefail
sdk="${ANDROID_HOME:?}"; tools="$sdk/cmdline-tools/latest/bin"; image="system-images;android-35;google_apis;x86_64"
"$tools/sdkmanager" platform-tools emulator "$image" </dev/null >/dev/null
echo no | "$tools/avdmanager" create avd --force --name store --package "$image" --device pixel_7_pro
nohup "$sdk/emulator/emulator" -avd store -no-window -no-audio -no-boot-anim -no-snapshot -gpu swiftshader_indirect \
  -memory 4096 -cores 4 > "$RUNNER_TEMP/emulator.log" 2>&1 &
timeout 600 "$sdk/platform-tools/adb" wait-for-device shell 'while [ "$(getprop sys.boot_completed)" != 1 ]; do sleep 2; done'
for s in window_animation_scale transition_animation_scale animator_duration_scale; do
  "$sdk/platform-tools/adb" shell settings put global "$s" 0
done
echo "$sdk/platform-tools" >> "$GITHUB_PATH"
